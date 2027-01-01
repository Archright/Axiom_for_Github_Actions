#!/usr/bin/env bash
# Validation helpers for Axiom Core's canonical CI contracts:
#   - axiom.ci-result.v1      (docs/spec/ci_result_contract.md)
#   - axiom.runtime-preflight.v1 (docs/spec/runtime_contract.md)
#
# The adapter only validates and consumes Core documents. It never derives a
# verdict: `ci_result_validate` checks schema identity and consistency, and
# `ci_result_verdict` prints Core's `runOutcome.verdict` verbatim.

# Closed coupling between Core's runOutcome.verdict and runOutcome.basis.
#
# Derived from Axiom Core v0.10.3 src/verification/accounting/run_accounting.nim
# (RunVerdictBasis): PASS carries PROVEN/REUSED/NO_OBLIGATION, a proof-level
# FAIL carries DISPROVED or SPEC_INJECTION (NONE for a FAIL without established
# disproof evidence), and BLOCKED/INCONCLUSIVE carry NONE. SPEC_INJECTION
# (v0.10.3+, #1760/#1781) is the fail-closed FAIL basis when a differential
# control carrier was SAT: the indictment is the spec injection, not the
# subject. The drift guard in tests/test_ci_contract.sh compares the union of
# these allowed basis values with the vendored Core vocabulary manifest
# tests/fixtures/core_run_verdict_basis_v0.10.3.json; an enum addition fails
# closed until the validator and manifest are updated together.
CI_RESULT_BASIS_BY_VERDICT='{"PASS":["PROVEN","REUSED","NO_OBLIGATION"],"FAIL":["DISPROVED","SPEC_INJECTION","NONE"],"BLOCKED":["NONE"],"INCONCLUSIVE":["NONE"]}'

# ci_result_basis_reason <file>
# Prints a named reason when runOutcome.verdict/basis is outside the closed
# vocabulary or violates the verdict->basis coupling; prints nothing when the
# pair is valid.
ci_result_basis_reason() {
  jq -r --argjson basis_by_verdict "$CI_RESULT_BASIS_BY_VERDICT" '
    ([ $basis_by_verdict[] | .[] ] | unique) as $known_basis |
    if type != "object" then
      "CI_RESULT_DOCUMENT_NOT_OBJECT"
    elif (.runOutcome | type) != "object" then
      "RUN_OUTCOME_MISSING"
    else
      .runOutcome as $ro |
      if ($ro.verdict | type) != "string" or (($basis_by_verdict | has($ro.verdict)) | not) then
        "RUN_OUTCOME_VERDICT_UNKNOWN: verdict=\($ro.verdict | tojson)"
      elif ($ro.basis | type) != "string" or (($known_basis | index($ro.basis)) == null) then
        "RUN_OUTCOME_BASIS_UNKNOWN: basis=\($ro.basis | tojson)"
      elif (($basis_by_verdict[$ro.verdict] | index($ro.basis)) == null) then
        "RUN_OUTCOME_VERDICT_BASIS_MISMATCH: verdict=\($ro.verdict) basis=\($ro.basis) allowed=\($basis_by_verdict[$ro.verdict] | join(","))"
      else
        ""
      end
    end
  ' "${1:-/dev/null}" 2>/dev/null || true
}

# ci_result_validate <file> <axiom-version> <ax-sha256> <repository> <commit> <binding-mode>
# Returns 0 only when the document is a self-consistent axiom.ci-result.v1
# result for this exact release binary, subject checkout, and binding mode.
ci_result_validate() {
  local file="${1:-}"
  local expected_version="${2:-}"
  local expected_bin_sha="${3:-}"
  local expected_repo="${4:-}"
  local expected_commit="${5:-}"
  local binding_mode="${6:-}"
  [ -f "$file" ] || return 1
  local basis_reason
  basis_reason="$(ci_result_basis_reason "$file")"
  if [ -n "$basis_reason" ]; then
    printf 'ci_result_validate: %s\n' "$basis_reason" >&2
    return 1
  fi
  jq -e \
    --arg version "$expected_version" \
    --arg bin "$expected_bin_sha" \
    --arg repo "$expected_repo" \
    --arg commit "$expected_commit" \
    --arg mode "$binding_mode" \
    --argjson basis_by_verdict "$CI_RESULT_BASIS_BY_VERDICT" '
      type == "object" and
      .schemaVersion == "axiom.ci-result.v1" and
      .state.schemaVersion == "axiom.report.v1" and
      (.state.canonicalRunDigest | type == "string" and test("^[0-9a-f]{64}$")) and
      .producer.name == "ax" and
      .producer.axiomVersion == $version and
      .producer.binarySha256 == $bin and
      (.subject | type == "object") and
      (.subject.commit == $commit) and
      (.subject.tree | type == "string" and test("^[0-9a-f]{40}$")) and
      .subject.bindingMode == $mode and
      .subjectStatus.matchesCurrent == true and
      (.subjectStatus.current | type == "object") and
      .subjectStatus.current.schemaVersion == "axiom.run-subject.v1" and
      .subjectStatus.current.commit == $commit and
      (.subjectStatus.current.tree | type == "string" and test("^[0-9a-f]{40}$")) and
      (.runOutcome as $ro |
        ($basis_by_verdict | has($ro.verdict)) and
        (($basis_by_verdict[$ro.verdict] | index($ro.basis)) != null)) and
      (.runOutcome.gateVerdict == "PASS" or .runOutcome.gateVerdict == "FAIL") and
      ((.runOutcome.verdict == "PASS") == (.runOutcome.gateVerdict == "PASS")) and
      (.runOutcome.planComplete | type == "boolean") and
      (.runOutcome.executionComplete | type == "boolean") and
      (.runOutcome.verificationComplete | type == "boolean") and
      (.runOutcome.reuseConditions | type == "array") and
      (.executionIdentity | type == "object") and
      (.exit.exitCode == 0 or .exit.exitCode == 1) and
      ((.exit.exitCode == 0) == (.runOutcome.verdict == "PASS")) and
      (.exit.axis == "CONTINUE" or .exit.axis == "BLOCK" or .exit.axis == "UNRESOLVED") and
      ((.exit.axis == "CONTINUE") == (.exit.exitCode == 0)) and
      (if $mode == "execution-bound" then
         (.subject.repository | type == "string") and
         ((.subject.repository | ascii_downcase) == ($repo | ascii_downcase)) and
         .subject.subjectBinding.schemaVersion == "axiom.ci-subject-binding.v1" and
         .subject.subjectBinding.mode == "execution-bound" and
         .subject.subjectBinding.enforcement == "execution-bound" and
         .subject.subjectBinding.claimsBoundToMeasurement == true and
         (.subject.subjectBinding.claimRelation == "exact" or
          .subject.subjectBinding.claimRelation == "ancestor") and
         (.subject.subjectBinding.declared.repository | type == "string") and
         ((.subject.subjectBinding.declared.repository | ascii_downcase) == ($repo | ascii_downcase)) and
         (.subject.subjectBinding.declared.commit | type == "string" and test("^[0-9a-fA-F]{40}$")) and
         .subject.subjectBinding.measured.commit == $commit and
         .subject.subjectBinding.measured.tree == .subject.tree and
         (.subject.subjectBinding.measured.repository | type == "string") and
         ((.subject.subjectBinding.measured.repository | ascii_downcase) == ($repo | ascii_downcase))
       elif $mode == "static" then
         .subject.subjectBinding.schemaVersion == "axiom.ci-subject-binding.v1" and
         .subject.subjectBinding.mode == "static" and
         .subject.subjectBinding.enforcement == "declared-claim" and
         .subject.subjectBinding.claimsBoundToMeasurement == false and
         (.subject.declared.repository | type == "string") and
         ((.subject.declared.repository | ascii_downcase) == ($repo | ascii_downcase)) and
         .subject.declared.commit == $commit
       else false end)
    ' "$file" >/dev/null 2>&1
}

# ci_result_verdict <file>
# Prints Core's canonical runOutcome.verdict verbatim.
ci_result_verdict() {
  jq -er '.runOutcome.verdict' "${1:-/dev/null}" 2>/dev/null
}

# runtime_preflight_validate <file> <axiom-version> <platform-id> [expected-lane[,lane...]]
# Returns 0 only for a READY axiom.runtime-preflight.v1 document bound to this
# Core version, runner platform and requested lanes (comma-separated; empty
# when no lane was requested). With no lane the document must echo an empty
# lanes array (the historical REQUIRED-only invocation). With lanes the
# document must echo exactly that ordered lane list, every component selected
# by any of them must be checked and OK, and rust-lane additionally requires
# the charon/rustup/lean records.
runtime_preflight_validate() {
  local file="${1:-}"
  local expected_version="${2:-}"
  local expected_platform="${3:-}"
  local expected_lanes="${4:-}"
  [ -f "$file" ] || return 1
  jq -e \
    --arg version "$expected_version" \
    --arg platform "$expected_platform" \
    --arg lanes_csv "$expected_lanes" '
      ($lanes_csv | split(",") | map(select(length > 0))) as $lanes |
      type == "object" and
      .schemaVersion == "axiom.runtime-preflight.v1" and
      .producer.name == "ax" and
      .producer.axiomVersion == $version and
      .contract.schemaVersion == "axiom.runtime-contract.v1" and
      .contract.axiomVersion == $version and
      .platform.id == $platform and
      .supportedPlatform == true and
      .status == "READY" and
      .ok == true and
      (if ($lanes | length) == 0 then
         (.lanes | type == "array" and length == 0)
       else
         (.lanes == $lanes) and
         (.components | map(select(. as $c |
            $c.requirement == "REQUIRED" or
            ($c.requirement == "CONDITIONAL" and
             (($c.requiredFor // []) | map(select(. as $r | ($lanes | index($r)) != null)) | length) > 0)
         )) | length > 0 and all(.[]; .checked == true and .ok == true and .status == "OK")) and
         (if ($lanes | index("rust-lane")) != null then
            ([.components[] | select(.name == "charon" or .name == "rustup" or .name == "lean")] |
               length == 3 and all(.[]; .checked == true and .ok == true and .status == "OK"))
          else true end)
       end) and
      (.components | type == "array" and length > 0) and
      (.blockers | type == "array" and length == 0)
    ' "$file" >/dev/null 2>&1
}
