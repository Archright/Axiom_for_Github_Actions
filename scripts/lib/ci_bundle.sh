#!/usr/bin/env bash
# Validation helpers for Axiom Core's Evidence Bundle v2 distribution shipped
# in official v0.9.0 (section 1b amendment / evidence bundle v2 section 11.2a):
#   - bundle root `evidence-verify` binary, bound by manifest.evidenceVerifierSha256
#   - `evidence-verify verify <bundle-dir> --profile core --json`
#     -> axiom.evidence-bundle.verify.v1 (exit 0 PASS, 1 FAIL, 2 usage/IO, 3 KERNEL_SKIPPED)
#   - `evidence-verify export <state> <owner/repo> <commit> <base-sha> <subject-root>
#       <out-dir> --canonical-export <dir> --propositions <path> ...`
#     consumes the canonical admission export set produced by `ax cert export`.
#
# Non-authority: the adapter only validates and projects Core's documents. The
# evidence bundle verify exit and its leg statuses verify a bundle directory;
# they are NOT a subject verdict. Neither an export result nor a verify outcome
# can change the Action's `verdict` or `exit-code`, which remain Core's
# `runOutcome.verdict` and the raw `ax prove` exit code.
#
# Opt-in: the follow-up is OFF by default. The caller enables it with the
# `bundle-followup` Action input (default `false`); when disabled the summary
# records `supported` only and no bundle command is ever invoked.

# bundle_version_supported <manifest-version>
# Returns 0 when the release manifest version is a bare X.Y.Z with X.Y.Z >=
# 0.9.0, the first official release shipping the standalone evidence verifier
# in the bundle (section 1b amendment). Older or malformed versions are
# unsupported and the adapter does not attempt bundle consumption.
bundle_version_supported() {
  local version="${1:-}"
  [[ "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 1
  local major=$((10#${BASH_REMATCH[1]}))
  local minor=$((10#${BASH_REMATCH[2]}))
  local patch=$((10#${BASH_REMATCH[3]}))
  if [ "$major" -gt 0 ]; then return 0; fi
  if [ "$minor" -gt 9 ]; then return 0; fi
  if [ "$minor" -eq 9 ] && [ "$patch" -ge 0 ]; then return 0; fi
  return 1
}

# bundle_cert_export_validate <file>
# Validates Core's `ax cert export --json` document (axiom.cert-export.v1):
# closed schema id, PASS|FAIL verdict, 64-hex certificateSetDigest on PASS,
# non-negative integer certificateCount, string diagnostics array.
bundle_cert_export_validate() {
  local file="${1:-}"
  [ -f "$file" ] || return 1
  jq -e '
    type == "object" and
    .schema == "axiom.cert-export.v1" and
    (.verdict == "PASS" or .verdict == "FAIL") and
    (.diagnostics | type == "array" and all(.[]; type == "string")) and
    (.certificateCount | type == "number" and . >= 0 and . == floor) and
    (if .verdict == "PASS"
     then (.certificateSetDigest | type == "string" and test("^[0-9a-f]{64}$"))
     else (.certificateSetDigest == null or (.certificateSetDigest | type == "string" and test("^[0-9a-f]{64}$")))
     end)
  ' "$file" >/dev/null 2>&1
}

# bundle_cert_verify_export_validate <file>
# Validates Core's `ax cert verify-export --json` document
# (axiom.cert-verify-export.v1): closed schema id, PASS|FAIL verdict, codes
# array, boolean certificateBodiesPresent, non-negative integer entryCount,
# closure in {executed, not-claimed}, 64-hex certificateSetDigest on PASS.
bundle_cert_verify_export_validate() {
  local file="${1:-}"
  [ -f "$file" ] || return 1
  jq -e '
    type == "object" and
    .schema == "axiom.cert-verify-export.v1" and
    (.verdict == "PASS" or .verdict == "FAIL") and
    (.reasonCode == null or (.reasonCode | type == "string")) and
    (.codes | type == "array" and all(.[]; type == "string")) and
    (.certificateBodiesPresent | type == "boolean") and
    (.entryCount | type == "number" and . >= 0 and . == floor) and
    (.closure == "executed" or .closure == "not-claimed") and
    (if .verdict == "PASS"
     then (.certificateSetDigest | type == "string" and test("^[0-9a-f]{64}$"))
     else (.certificateSetDigest == null or (.certificateSetDigest | type == "string" and test("^[0-9a-f]{64}$")))
     end)
  ' "$file" >/dev/null 2>&1
}

# bundle_verify_outcome_validate <file>
# Validates Core's `evidence-verify verify --json` outcome
# (axiom.evidence-bundle.verify.v1): closed schema id, exitCode in {0,1,3},
# six named legs with closed status vocabulary, requiredLegs subset of the leg
# names, 64-hex digests, non-negative integer certCount. Exit-code coupling: a
# required leg that is not PASS must be FAIL when exitCode is 1, and exitCode 0
# requires every required leg to be PASS (Core's fail-closed coupling).
bundle_verify_outcome_validate() {
  local file="${1:-}"
  [ -f "$file" ] || return 1
  jq -e '
    def isSha: type == "string" and test("^[0-9a-f]{64}$");
    def isLegName: . == "bundleContent" or . == "certEvidence" or . == "subjectBinding"
      or . == "kernel" or . == "provenance" or . == "mergeAuthority";
    type == "object" and
    .schema == "axiom.evidence-bundle.verify.v1" and
    (.exitCode == 0 or .exitCode == 1 or .exitCode == 3) and
    (.legs | type == "array" and length == 6) and
    (all(.legs[];
      type == "object" and
      (.name | isLegName) and
      (.status == "PASS" or .status == "FAIL" or .status == "NOT_CHECKED" or .status == "SKIPPED") and
      (.detail | type == "string"))) and
    ([.legs[].name] | sort) == (["bundleContent","certEvidence","subjectBinding","kernel","provenance","mergeAuthority"] | sort) and
    (.requiredLegs | type == "array" and all(.[]; type == "string" and isLegName)) and
    (.evidenceDigest | isSha) and
    (.provenanceDigest | isSha) and
    (.bundleDigest | isSha) and
    (.certCount | type == "number" and . >= 0 and . == floor) and
    (if .exitCode == 0 then
       ([.requiredLegs[] as $r | any(.legs[]; .name == $r and .status == "PASS")] | all)
     else true end) and
    (if .exitCode == 1 then
       ([.requiredLegs[] as $r | any(.legs[]; .name == $r and .status != "PASS")] | any)
     else true end)
  ' "$file" >/dev/null 2>&1
}

# bundle_verify_outcome_value <file> <field>
# Prints one scalar summary field of a validated verify outcome verbatim:
# exitCode, evidenceDigest, provenanceDigest, bundleDigest, certCount.
bundle_verify_outcome_value() {
  local file="${1:-}" field="${2:-}"
  case "$field" in
    exitCode|evidenceDigest|provenanceDigest|bundleDigest|certCount)
      jq -er --arg f "$field" '.[$f]' "$file" 2>/dev/null ;;
    requiredLegs)
      jq -ec '.requiredLegs' "$file" 2>/dev/null ;;
    *) return 1 ;;
  esac
}

# bundle_proof_state_propositions <state-file> <out-file>
# Builds the `-propositions` map for `evidence-verify export` from the proof
# state's sealed canonicalEvidence rows (propositionHash -> canonicalProposition).
# The certificate body does not persist the proposition text; the sealed run
# state does. Exits 1 when the state has no sealed canonicalEvidence rows or a
# row lacks the proposition text (export would fail anyway; fail early here).
bundle_proof_state_propositions() {
  local state_file="${1:-}" out_file="${2:-}"
  [ -f "$state_file" ] || return 1
  jq -e '
    [ (.unitEvidenceRefs // {}) | to_entries[]
      | .value.canonicalEvidence
      | select(type == "object" and (.propositionHash | type == "string" and test("^[0-9a-f]{64}$"))
               and (.canonicalProposition | type == "string" and length > 0))
      | {propositionHash, proposition: .canonicalProposition} ]
    | {propositions: .}
    | if (.propositions | length) == 0 then error("no sealed canonicalEvidence rows") else . end
  ' "$state_file" > "$out_file" 2>/dev/null || return 1
  return 0
}

# bundle_proof_state_targets <state-file>
# Prints the declared canonical export scope targets: every unitEvidenceRefs
# key that carries sealed canonicalEvidence (one per line, sorted). These are
# the run's evidence claims; a non-SATISFIED row without canonicalEvidence is
# not a claim.
bundle_proof_state_targets() {
  local state_file="${1:-}"
  [ -f "$state_file" ] || return 0
  jq -r '
    (.unitEvidenceRefs // {}) | to_entries[]
    | select(.value.canonicalEvidence != null and (.value.canonicalEvidence | type) == "object")
    | .key
  ' "$state_file" 2>/dev/null | LC_ALL=C sort -u
}

# bundle_verifier_check <extracted-bundle-root> <manifest-evidence-verifier-sha256>
# Verifies the extracted `evidence-verify` binary against the manifest field.
# Returns 0 when the binary exists, is executable, and its sha256 equals the
# manifest value. Callers gate on a non-empty manifest digest (older releases
# have no field and no binary).
bundle_verifier_check() {
  local bundle_root="${1:-}" expected_sha="${2:-}"
  local binary="$bundle_root/evidence-verify"
  [ -f "$binary" ] || return 1
  [ -x "$binary" ] || return 1
  local actual
  actual="$(sha256sum "$binary" | awk '{print $1}')"
  [ "$actual" = "$expected_sha" ]
}

# bundle_consume <bundle-root> <ax-bin> <state-root> <state-file> <diag-dir>
#                <manifest-version> <prove-exit> <state-present> <opt-in>
#                <subject-repository> <subject-commit> <subject-dir>
#                <manifest-evidence-verifier-sha256> <manifest-verifier-build-id>
#
# Attempt Core's Evidence Bundle v2 follow-up when the caller opted in
# (`bundle-followup` Action input, default off: `true` or `1`), the release
# ships the standalone verifier (manifest version >= 0.9.0 with a 64-hex
# `evidenceVerifierSha256`), `ax prove` completed in-contract (exit 0/1), a
# proof state was persisted, and the run accounting is not broken:
#   1. `ax cert export --vault <state>/build/certificates --out <diag>/canonical-export
#      --target <unit>... --json` (claim scope = the run's sealed
#      canonicalEvidence unit keys);
#   2. `ax cert verify-export --bundle <canonical-export>/vault --target ... --json`;
#   3. `evidence-verify export <state> <repo> <commit> <base> <subject-dir>
#      <diag>/evidence-bundle --canonical-export <canonical-export>
#      --propositions <map built from the state> ...` (consumes the canonical
#      export set; never walks a vault);
#   4. `evidence-verify verify <diag>/evidence-bundle --profile core --json`
#      (bundle-only legs: bundleContent, certEvidence, subjectBinding).
#
# Non-authority: this function never touches the caller's VERDICT or AX_EXIT,
# never fails the step, and never promotes a leg status. Results are validated
# fail-closed against Core's documents and summarized in
# <diag>/bundle-summary.json. The evidence bundle directory is retained only
# when export and verify both PASS; any other outcome removes it.
#
# Sets globals (read by the caller): BUNDLE_STATUS (unsupported | not-attempted
# | produced | not-produced), BUNDLE_PATH, BUNDLE_VERIFY_EXIT,
# BUNDLE_EVIDENCE_DIGEST, BUNDLE_PROVENANCE_DIGEST, BUNDLE_BUNDLE_DIGEST,
# BUNDLE_CERT_COUNT, BUNDLE_REQUIRED_LEGS, and writes the summary JSON.
bundle_consume() {
  local bundle_root="${1:-}"
  local ax_bin="${2:-}"
  local state_root="${3:-}"
  local state_file="${4:-}"
  local diag_dir="${5:-}"
  local manifest_version="${6:-}"
  local prove_exit="${7:-}"
  local state_present="${8:-}"
  local opt_in="${9:-false}"
  local subject_repo="${10:-}"
  local subject_commit="${11:-}"
  local subject_dir="${12:-}"
  local verifier_sha="${13:-}"
  local verifier_build_id="${14:-}"
  local summary="$diag_dir/bundle-summary.json"

  BUNDLE_STATUS="not-attempted"
  BUNDLE_PATH=""
  BUNDLE_VERIFY_EXIT=""
  BUNDLE_EVIDENCE_DIGEST=""
  BUNDLE_PROVENANCE_DIGEST=""
  BUNDLE_BUNDLE_DIGEST=""
  BUNDLE_CERT_COUNT=""
  BUNDLE_REQUIRED_LEGS=""

  local supported_json="false"
  if bundle_version_supported "$manifest_version" \
    && [[ "$verifier_sha" =~ ^[0-9a-f]{64}$ ]]; then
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

  if [ "$supported_json" = "false" ]; then
    BUNDLE_STATUS="unsupported"
  fi

  local out_dir="$diag_dir/evidence-bundle"
  local canon_dir="$diag_dir/canonical-export"
  local props_file="$diag_dir/bundle-propositions.json"
  local canon_export_json="$diag_dir/canonical-export.json"
  local canon_export_err="$diag_dir/canonical-export.err"
  local canon_verify_json="$diag_dir/cert-export-verification.json"
  local canon_verify_err="$diag_dir/cert-export-verification.err"
  local export_json="$diag_dir/bundle-export.json"
  local export_err="$diag_dir/bundle-export.err"
  local verify_json="$diag_dir/bundle-verify.json"
  local verify_err="$diag_dir/bundle-verify.err"

  local canon_export_present_json="false"
  local canon_export_valid_json="false"
  local canon_export_exit_json="null"
  local canon_export_verdict_json="null"
  local canon_export_digest_json="null"
  local canon_export_count_json="null"
  local canon_verify_present_json="false"
  local canon_verify_valid_json="false"
  local canon_verify_exit_json="null"
  local canon_verify_verdict_json="null"
  local export_present_json="false"
  local export_valid_json="false"
  local export_exit_json="null"
  local export_detail_json="null"
  local verify_present_json="false"
  local verify_valid_json="false"
  local verify_exit_json="null"
  local verify_evidence_json="null"
  local verify_provenance_json="null"
  local verify_bundle_digest_json="null"
  local verify_cert_count_json="null"
  local verify_required_legs_json="null"
  local verify_legs_json="null"

  if [ "$attempted_json" = "true" ]; then
    rm -rf "$out_dir" "$canon_dir" "$props_file" "$canon_export_json" "$canon_export_err" \
      "$canon_verify_json" "$canon_verify_err" "$export_json" "$export_err" \
      "$verify_json" "$verify_err"
    local failed_detail=""
    local targets=()
    if bundle_proof_state_propositions "$state_file" "$props_file"; then
      while IFS= read -r t; do
        [ -n "$t" ] && targets+=(--target "$t")
      done < <(bundle_proof_state_targets "$state_file")
    fi
    if [ "${#targets[@]}" -eq 0 ] || [ ! -s "$props_file" ]; then
      failed_detail="no sealed canonicalEvidence rows in the proof state"
    fi

    if [ -z "$failed_detail" ]; then
      local cexp_exit=0
      set +e
      (
        cd "$bundle_root" || exit 1
        AXIOM_ROOT="$bundle_root" AXIOM_STATE_DIR="$state_root" "$ax_bin" cert export \
          --vault "$state_root/build/certificates" --out "$canon_dir" \
          "${targets[@]}" --json
      ) > "$canon_export_json" 2> "$canon_export_err"
      cexp_exit=$?
      set -e
      canon_export_exit_json="$cexp_exit"
      if [ -s "$canon_export_json" ]; then
        canon_export_present_json="true"
        if bundle_cert_export_validate "$canon_export_json"; then
          canon_export_valid_json="true"
          canon_export_verdict_json="$(jq -c '.verdict' "$canon_export_json")"
          canon_export_digest_json="$(jq -c '.certificateSetDigest' "$canon_export_json")"
          canon_export_count_json="$(jq -c '.certificateCount' "$canon_export_json")"
        fi
      fi
      if [ "$canon_export_valid_json" != "true" ] || [ "$cexp_exit" != "0" ] \
        || [ "$(jq -r '.verdict' "$canon_export_json" 2>/dev/null)" != "PASS" ]; then
        failed_detail="canonical certificate export was refused (exit $cexp_exit): $(head -c 400 "$canon_export_json" 2>/dev/null | tr '\n' ' ')"
      fi
    fi

    if [ -z "$failed_detail" ]; then
      local cv_exit=0
      set +e
      (
        cd "$bundle_root" || exit 1
        AXIOM_ROOT="$bundle_root" AXIOM_STATE_DIR="$state_root" "$ax_bin" cert verify-export \
          --bundle "$canon_dir/vault" "${targets[@]}" --json
      ) > "$canon_verify_json" 2> "$canon_verify_err"
      cv_exit=$?
      set -e
      canon_verify_exit_json="$cv_exit"
      if [ -s "$canon_verify_json" ]; then
        canon_verify_present_json="true"
        if bundle_cert_verify_export_validate "$canon_verify_json"; then
          canon_verify_valid_json="true"
          canon_verify_verdict_json="$(jq -c '.verdict' "$canon_verify_json")"
        fi
      fi
      if [ "$canon_verify_valid_json" != "true" ] || [ "$cv_exit" != "0" ] \
        || [ "$(jq -r '.verdict' "$canon_verify_json" 2>/dev/null)" != "PASS" ]; then
        failed_detail="canonical certificate export verification did not PASS (exit $cv_exit): $(head -c 400 "$canon_verify_json" 2>/dev/null | tr '\n' ' ')"
      fi
    fi

    if [ -z "$failed_detail" ] && bundle_proof_state_propositions "$state_file" "$props_file"; then
      local exp_exit=0
      local exp_args=(export "$state_file" "$subject_repo" "$subject_commit" "$subject_commit"
        "$subject_dir" "$out_dir" --canonical-export "$canon_dir" --propositions "$props_file"
        --head-sha "$subject_commit")
      [ -n "${GITHUB_RUN_ID:-}" ] && exp_args+=(--run-id "$GITHUB_RUN_ID")
      [ -n "${GITHUB_RUN_ATTEMPT:-}" ] && exp_args+=(--run-attempt "$GITHUB_RUN_ATTEMPT")
      [ -n "${GITHUB_EVENT_NAME:-}" ] && exp_args+=(--event "$GITHUB_EVENT_NAME")
      if [ -n "${GITHUB_WORKFLOW_REF:-}" ]; then
        # owner/repo/.github/workflows/x.yml@refs/... -> .github/workflows/x.yml
        local wf_ref="$GITHUB_WORKFLOW_REF"
        local wf_path="${wf_ref%%@*}"
        wf_path="${wf_path#*/}"
        wf_path="${wf_path#*/}"
        [ -n "$wf_path" ] && exp_args+=(--workflow-path "$wf_path" --workflow-ref "$wf_ref")
      fi
      set +e
      (
        cd "$bundle_root" || exit 1
        AXIOM_ROOT="$bundle_root" "$bundle_root/evidence-verify" "${exp_args[@]}"
      ) > "$export_json" 2> "$export_err"
      exp_exit=$?
      set -e
      export_exit_json="$exp_exit"
      export_detail_json="$(head -c 600 "$export_err" 2>/dev/null | tr '\n' ' ' | jq -Rs '.' 2>/dev/null || echo null)"
      if [ -s "$export_json" ]; then
        export_present_json="true"
      fi
      if [ "$exp_exit" != "0" ] || [ ! -f "$out_dir/manifest.json" ]; then
        failed_detail="evidence-verify export was refused (exit $exp_exit): $(head -c 400 "$export_err" 2>/dev/null | tr '\n' ' ')"
        export_valid_json="false"
      else
        export_valid_json="true"
      fi
    fi

    if [ -z "$failed_detail" ]; then
      local ver_exit=0
      set +e
      (
        cd "$bundle_root" || exit 1
        AXIOM_ROOT="$bundle_root" "$bundle_root/evidence-verify" verify "$out_dir" --profile core --json
      ) > "$verify_json" 2> "$verify_err"
      ver_exit=$?
      set -e
      verify_exit_json="$ver_exit"
      if [ -s "$verify_json" ]; then
        verify_present_json="true"
        if bundle_verify_outcome_validate "$verify_json"; then
          verify_valid_json="true"
          verify_evidence_json="$(jq -c '.evidenceDigest' "$verify_json")"
          verify_provenance_json="$(jq -c '.provenanceDigest' "$verify_json")"
          verify_bundle_digest_json="$(jq -c '.bundleDigest' "$verify_json")"
          verify_cert_count_json="$(jq -c '.certCount' "$verify_json")"
          verify_required_legs_json="$(jq -c '.requiredLegs' "$verify_json")"
          verify_legs_json="$(jq -c '.legs' "$verify_json")"
          BUNDLE_VERIFY_EXIT="$(jq -r '.exitCode' "$verify_json")"
          [[ "$BUNDLE_VERIFY_EXIT" =~ ^[0-9]+$ ]] || BUNDLE_VERIFY_EXIT=""
        fi
      fi
      if [ "$verify_valid_json" = "true" ] && [ "$ver_exit" = "0" ] \
        && [ "$(jq -r '.exitCode' "$verify_json")" = "0" ]; then
        BUNDLE_STATUS="produced"
        BUNDLE_PATH="evidence-bundle"
        BUNDLE_EVIDENCE_DIGEST="$(jq -r '.evidenceDigest' "$verify_json")"
        BUNDLE_PROVENANCE_DIGEST="$(jq -r '.provenanceDigest' "$verify_json")"
        BUNDLE_BUNDLE_DIGEST="$(jq -r '.bundleDigest' "$verify_json")"
        BUNDLE_CERT_COUNT="$(jq -r '.certCount' "$verify_json")"
        BUNDLE_REQUIRED_LEGS="$(jq -c '.requiredLegs' "$verify_json")"
      else
        failed_detail="evidence-verify verify (profile core) did not PASS (exit $ver_exit): $(head -c 400 "$verify_json" 2>/dev/null | tr '\n' ' ')"
      fi
    fi

    if [ "$BUNDLE_STATUS" != "produced" ]; then
      BUNDLE_STATUS="not-produced"
      BUNDLE_PATH=""
      BUNDLE_VERIFY_EXIT=""
      BUNDLE_EVIDENCE_DIGEST=""
      BUNDLE_PROVENANCE_DIGEST=""
      BUNDLE_BUNDLE_DIGEST=""
      BUNDLE_CERT_COUNT=""
      BUNDLE_REQUIRED_LEGS=""
      export_detail_json="$(printf '%s' "$failed_detail" | jq -Rs '.' 2>/dev/null || echo null)"
      rm -rf "$out_dir"
    fi
  fi

  # shellcheck disable=SC2034  # globals consumed by run-axiom.sh
  : "$BUNDLE_STATUS" "$BUNDLE_PATH" "$BUNDLE_VERIFY_EXIT" "$BUNDLE_EVIDENCE_DIGEST" \
    "$BUNDLE_PROVENANCE_DIGEST" "$BUNDLE_BUNDLE_DIGEST" "$BUNDLE_CERT_COUNT" \
    "$BUNDLE_REQUIRED_LEGS"

  jq -n \
    --argjson opt_in "$opt_in_json" \
    --argjson supported "$supported_json" \
    --argjson attempted "$attempted_json" \
    --arg status "$BUNDLE_STATUS" \
    --arg bundle_path "$BUNDLE_PATH" \
    --arg verifier_sha "$verifier_sha" \
    --arg verifier_build_id "$verifier_build_id" \
    --argjson canon_export_present "$canon_export_present_json" \
    --argjson canon_export_valid "$canon_export_valid_json" \
    --argjson canon_export_exit "$canon_export_exit_json" \
    --argjson canon_export_verdict "$canon_export_verdict_json" \
    --argjson canon_export_digest "$canon_export_digest_json" \
    --argjson canon_export_count "$canon_export_count_json" \
    --argjson canon_verify_present "$canon_verify_present_json" \
    --argjson canon_verify_valid "$canon_verify_valid_json" \
    --argjson canon_verify_exit "$canon_verify_exit_json" \
    --argjson canon_verify_verdict "$canon_verify_verdict_json" \
    --argjson export_present "$export_present_json" \
    --argjson export_valid "$export_valid_json" \
    --argjson export_exit "$export_exit_json" \
    --argjson export_detail "$export_detail_json" \
    --argjson verify_present "$verify_present_json" \
    --argjson verify_valid "$verify_valid_json" \
    --argjson verify_exit "$verify_exit_json" \
    --argjson verify_evidence "$verify_evidence_json" \
    --argjson verify_provenance "$verify_provenance_json" \
    --argjson verify_bundle_digest "$verify_bundle_digest_json" \
    --argjson verify_cert_count "$verify_cert_count_json" \
    --argjson verify_required_legs "$verify_required_legs_json" \
    --argjson verify_legs "$verify_legs_json" \
    '{
      optIn: $opt_in,
      supported: $supported,
      attempted: $attempted,
      status: $status,
      bundlePath: $bundle_path,
      verifier: {sha256: $verifier_sha, buildId: $verifier_build_id},
      canonicalExport: {
        present: $canon_export_present,
        valid: $canon_export_valid,
        exitCode: $canon_export_exit,
        verdict: $canon_export_verdict,
        certificateSetDigest: $canon_export_digest,
        certificateCount: $canon_export_count
      },
      canonicalExportVerification: {
        present: $canon_verify_present,
        valid: $canon_verify_valid,
        exitCode: $canon_verify_exit,
        verdict: $canon_verify_verdict
      },
      export: {
        present: $export_present,
        valid: $export_valid,
        exitCode: $export_exit,
        detail: $export_detail
      },
      verify: {
        present: $verify_present,
        valid: $verify_valid,
        exitCode: $verify_exit,
        evidenceDigest: $verify_evidence,
        provenanceDigest: $verify_provenance,
        bundleDigest: $verify_bundle_digest,
        certCount: $verify_cert_count,
        requiredLegs: $verify_required_legs,
        legs: $verify_legs
      }
    }' > "$summary"
  return 0
}
