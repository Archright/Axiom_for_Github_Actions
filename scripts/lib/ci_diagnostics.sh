#!/usr/bin/env bash
# Rendering and validation of Axiom Core's optional `axiom.ci-diagnostics.v1`
# block (docs/spec/ci_result_contract.md §3.8) as GitHub workflow annotations.
#
# Non-authority: diagnostics never changes runOutcome.verdict, the exit code o
# the step/job outcome. GitHub annotation commands only add issues to the log:
#   ::error file={name},line={line},endLine={endLine},title={title}::{message}
#   ::warning ...
#   ::notice ...
# Step outcome is decided by the process exit code alone (actions/runne
# IssueCommandExtension calls AddIssue only; it never touches CommandResult).
#
# Official escaping (actions/toolkit packages/core/src/command.ts):
#   escapeData     : % -> %25, CR -> %0D, LF -> %0A
#   escapeProperty : % -> %25, CR -> %0D, LF -> %0A, : -> %3A, , -> %2C
#
# Platform cap: the Actions runner keeps at most 10 issues per type per step
# (ExecutionContext._maxCountPerIssueType = 10), so this adapter emits at most
# 10 annotations per severity (error/warning/notice) and records the rest in
# the omitted count. Core severity maps 1:1: error->::error, warning->::warning,
# info->::notice.

CI_ANNOTATION_MAX_PER_SEVERITY=10

# gha_escape_data <text>
# Message-area escaping for GitHub workflow commands.
gha_escape_data() {
  local s="${1:-}"
  s="${s//%/%25}"
  s="${s//$'\r'/%0D}"
  s="${s//$'\n'/%0A}"
  printf '%s' "$s"
}

# gha_escape_property <text>
# Property-area escaping (file/title/... values before `::`).
gha_escape_property() {
  local s="${1:-}"
  s="${s//%/%25}"
  s="${s//$'\r'/%0D}"
  s="${s//$'\n'/%0A}"
  s="${s//:/%3A}"
  s="${s//,/%2C}"
  printf '%s' "$s"
}

# ci_annotation_level <severity>
# Core severity -> GitHub workflow command level (1:1, never promoted).
ci_annotation_level() {
  case "${1:-}" in
    error) printf 'error' ;;
    warning) printf 'warning' ;;
    info) printf 'notice' ;;
    *) return 1 ;;
  esac
}

# ci_diagnostic_path_safe <path>
# Defense in depth for the annotation `file` property: workspace-relative path
# without absolute root, backslash, NUL, control characters, or dot segments.
ci_diagnostic_path_safe() {
  local p="${1:-}"
  [ -n "$p" ] || return 1
  case "$p" in
    /*|*\\*|*$'\n'*|*$'\r'*|*$'\t'*) return 1 ;;
  esac
  case "/$p/" in
    *"/../"*|*"/./"*|*"//"*) return 1 ;;
  esac
  return 0
}

# ci_diagnostics_validate <ci-result.json>
# Returns 0 when the optional diagnostics block is PRESENT and is a valid
# axiom.ci-diagnostics.v1 document: closed code/severity pairing, sorted
# unique units, totalCount/truncated/items consistency, <=100 items, safe
# location paths and 1-based line ranges, 64-hex blob digest. Returns nonzero
# when the block is absent, the document is unreadable, or the block is malformed.
ci_diagnostics_validate() {
  local file="${1:-}"
  [ -f "$file" ] || return 1
  jq -e '
    def isHex64: type == "string" and test("^[0-9a-f]{64}$");
    def safePath:
      type == "string" and length > 0 and
      (startswith("/") | not) and
      (contains("\\") | not) and
      (contains("\u0000") | not) and
      (split("/") | all(. != "" and . != "." and . != ".."));
    def pairOk:
      (.code == "unit.disproved" and .severity == "error") or
      (.code == "unit.unresolved" and .severity == "warning") or
      (.code == "unit.verified" and .severity == "info");
    def locOk:
      type == "object" and
      ((keys | sort) == ["blobSha256", "endLine", "file", "line", "symbol"]) and
      (.file | safePath) and
      (.line | type == "number" and floor == . and . >= 1) and
      (.endLine | type == "number" and floor == . and . >= 1) and
      (.endLine >= .line) and
      (.symbol | type == "string" and length > 0) and
      (.blobSha256 | isHex64);
    def itemOk:
      (.unit | type == "string" and length > 0) and
      (.code | IN("unit.disproved", "unit.unresolved", "unit.verified")) and
      (.severity | IN("error", "warning", "info")) and
      pairOk and
      (.message | type == "string" and length > 0) and
      (.location == null or (.location | locOk));
    . as $doc |
    if ($doc | has("diagnostics") | not) then false
    else
      $doc.diagnostics as $d |
      ($d | type == "object") and
      ($d.schemaVersion == "axiom.ci-diagnostics.v1") and
      ($d.totalCount | type == "number" and floor == . and . >= 0) and
      ($d.truncated | type == "boolean") and
      ($d.items | type == "array" and length <= 100) and
      ($d.truncated == ($d.totalCount > 100)) and
      (if $d.totalCount > 100 then ($d.items | length) == 100
       else ($d.items | length) == $d.totalCount end) and
      ([ $d.items[].unit ] as $u | ($u | sort) == $u and ($u | unique) == $u) and
      ($d.items | all(itemOk))
    end
  ' "$file" >/dev/null 2>&1
}

# ci_diagnostics_write_summary <summary.json> <present> <valid> <totalCount> \
#                              <itemsCount> <annotationCount> <omittedCount> \
#                              <emittedError> <emittedWarning> <emittedNotice> \
#                              <omittedError> <omittedWarning> <omittedNotice>
ci_diagnostics_write_summary() {
  local out="$1" present="$2" valid="$3" total="$4" items_count="$5"
  local emitted="$6" omitted="$7"
  local e_err="$8" e_warn="$9" e_notice="${10}" o_err="${11}" o_warn="${12}" o_notice="${13}"
  jq -n \
    --argjson present "$present" \
    --argjson valid "$valid" \
    --argjson totalCount "$total" \
    --argjson itemsCount "$items_count" \
    --argjson annotationCount "$emitted" \
    --argjson omittedCount "$omitted" \
    --argjson eErr "$e_err" --argjson eWarn "$e_warn" --argjson eNotice "$e_notice" \
    --argjson oErr "$o_err" --argjson oWarn "$o_warn" --argjson oNotice "$o_notice" \
    '{
      present: $present,
      valid: $valid,
      totalCount: $totalCount,
      itemsCount: $itemsCount,
      annotationCount: $annotationCount,
      omittedCount: $omittedCount,
      emittedBySeverity: {error: $eErr, warning: $eWarn, notice: $eNotice},
      omittedBySeverity: {error: $oErr, warning: $oWarn, notice: $oNotice}
    }' > "$out"
}

# ci_diagnostics_absent_summary <summary.json>
ci_diagnostics_absent_summary() {
  ci_diagnostics_write_summary "${1:?}" false true 0 0 0 0 0 0 0 0 0 0
}

# ci_diagnostics_invalid_summary <summary.json>
ci_diagnostics_invalid_summary() {
  ci_diagnostics_write_summary "${1:?}" true false 0 0 0 0 0 0 0 0 0 0
}

# ci_diagnostics_emit <ci-result.json> <summary.json>
# Prints GitHub workflow annotation commands for a VALID diagnostics block and
# writes the emission summary. Never fails the step: the caller's exit code is
# unchanged. Core severity maps 1:1 to the annotation level (error -> ::error,
# warning -> ::warning, info -> ::notice; never promoted). Each severity type
# is capped at CI_ANNOTATION_MAX_PER_SEVERITY (the Actions runner keeps at most
# 10 issues per type per step), and items beyond the cap are counted as
# omitted. Messages are transported base64-encoded from jq so embedded tabs
# and newlines survive intact.
ci_diagnostics_emit() {
  local file="${1:?}" summary="${2:?}"
  local -A emitted=([error]=0 [warning]=0 [notice]=0)
  local -A omitted=([error]=0 [warning]=0 [notice]=0)
  local emitted_total=0 omitted_total=0 items_total=0
  local core_total
  core_total="$(jq -r '.diagnostics.totalCount' "$file")"
  local _unit code severity message_b64 message loc_file loc_line loc_end
  local level title file_prop props
  while IFS=$'\t' read -r _unit code severity message_b64 loc_file loc_line loc_end; do
    message="$(printf '%s' "$message_b64" | base64 -d)"
    items_total=$((items_total + 1))
    level="$(ci_annotation_level "$severity")" || continue
    if [ "${emitted[$level]}" -ge "$CI_ANNOTATION_MAX_PER_SEVERITY" ]; then
      omitted[$level]=$((omitted[$level] + 1))
      omitted_total=$((omitted_total + 1))
      continue
    fi
    title="Axiom ${code}"
    props=""
    if [ -n "$loc_file" ] && ci_diagnostic_path_safe "$loc_file"; then
      file_prop="$(gha_escape_property "$loc_file")"
      props="file=${file_prop},line=${loc_line},endLine=${loc_end}"
    fi
    if [ -n "$props" ]; then
      props="${props},title=$(gha_escape_property "$title")"
      printf '::%s %s::%s\n' "$level" "$props" "$(gha_escape_data "$message")"
    else
      printf '::%s title=%s::%s\n' "$level" "$(gha_escape_property "$title")" "$(gha_escape_data "$message")"
    fi
    emitted[$level]=$((emitted[$level] + 1))
    emitted_total=$((emitted_total + 1))
  done < <(jq -r '.diagnostics.items[] |
      [ .unit, .code, .severity, (.message | @base64),
        (if .location == null then "" else .location.file end),
        (if .location == null then "" else (.location.line | tostring) end),
        (if .location == null then "" else (.location.endLine | tostring) end)
      ] | @tsv' "$file")
  ci_diagnostics_write_summary "$summary" true true "$core_total" "$items_total" \
    "$emitted_total" "$omitted_total" \
    "${emitted[error]}" "${emitted[warning]}" "${emitted[notice]}" \
    "${omitted[error]}" "${omitted[warning]}" "${omitted[notice]}"
  return 0
}
