#!/usr/bin/env bash
# Validation and consumption helpers for Axiom Core's runtime contract
# (`axiom.runtime-contract.v1`, docs/spec/runtime_contract.md).
#
# Core owns the contract bytes (shipped in the verified release bundle at
# config/runtime/axiom.runtime-contract.json and digest-bound by
# manifest.runtimeContractSha256) and Core's preflight (`ax version --preflight
# --json`) remains the final READY authority. This library only:
#   1. validates the contract vocabulary fail-closed before the adapter
#      provisions anything from it;
#   2. derives the official download URL for a pinned component asset from
#      Core's manifest (no adapter-side version table);
#   3. provisions the REQUIRED runtime components named by the contract into a
#      temp runtime directory (no hardcoded versions/sources) and writes env
#      overrides so that Core's own preflight sees the provisioned tools.
#
# The adapter never decides readiness: even after provisioning it always runs
# `ax version --preflight --json` and requires READY.
#
# Scope of the first vertical slice (honest, fail-closed):
#   - z3: manifest sha256 + official release URL -> temp extraction, exported
#     as AXIOM_Z3_PATH (Core resolves AXIOM_Z3_PATH first in preflight and
#     solver/kernel execution).
#   - libpcre3: present on the runner -> no-op. Otherwise the pinned .deb is
#     materialized into the system library directory via the proven staging
#     recipe (staging avoids the merged-/usr symlink replacement hazard; see
#     Core's own setup-axiom-toolchain action) and `ldconfig` is refreshed.
#     This requires privilege (sudo or root); without it the adapter records
#     the honest refusal and lets Core preflight report NOT_READY.
#   - git: presence only, no provisioning.
#   - CONDITIONAL components (nim, lean): NOT provisioned in this slice; the
#     adapter has no honest lane selection for them yet (Core selects
#     CONDITIONAL components only by explicit --lane, and the adapter invokes
#     `ax prove` without lane flags). They are recorded as not-provisioned so
#     the diagnostic artifact stays truthful.

# runtime_contract_validate <contract-json>
# Returns 0 only for a supported axiom.runtime-contract.v1 document with a
# non-empty components array and only closed requirement/versionMatch
# vocabularies. Rejects unknown schemas and malformed shapes fail-closed.
runtime_contract_validate() {
  local file="${1:-}"
  [ -f "$file" ] || return 1
  jq -e '
    def reqOk: . == "REQUIRED" or . == "CONDITIONAL" or . == "NOT_REQUIRED";
    def matchOk: . == "output-contains" or . == "presence" or
                 . == "ldconfig-presence" or . == "not-required";
    def assetOk:
      type == "object" and
      (.asset | type == "string" and length > 0) and
      (.digest | type == "string" and test("^[0-9a-f]{64}$"));
    def compOk:
      type == "object" and
      (.name | type == "string" and length > 0) and
      (.requirement | reqOk) and
      (.requiredFor | type == "array" and all(.[]; type == "string")) and
      (.versionMatch | matchOk) and
      (.officialSource | type == "string" and length > 0) and
      (.sha256 | type == "array" and all(.[]; assetOk)) and
      (if .requirement == "NOT_REQUIRED" then true
       else (.expectedVersion | type == "string") end);
    type == "object" and
    .schemaVersion == "axiom.runtime-contract.v1" and
    (.axiomVersion | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) and
    (.supportedPlatforms | type == "array" and length > 0 and all(.[]; type == "string")) and
    (.components | type == "array" and length > 0 and all(.[]; compOk))
  ' "$file" >/dev/null 2>&1
}

# runtime_contract_platform_supported <contract-json> <platform-id>
# Returns 0 when the contract declares the normalized platform id.
runtime_contract_platform_supported() {
  local file="${1:-}" platform="${2:-}"
  [ -f "$file" ] || return 1
  jq -e --arg p "$platform" '.supportedPlatforms | index($p) != null' "$file" >/dev/null 2>&1
}

# runtime_contract_component <contract-json> <name>
# Prints one component object compactly (exits nonzero when absent).
runtime_contract_component() {
  local file="${1:-}" name="${2:-}"
  [ -f "$file" ] || return 1
  jq -ec --arg n "$name" '.components[] | select(.name == $n)' "$file" 2>/dev/null
}

# runtime_contract_asset_url <official-source> <asset-name>
# Derives the official download URL for a pinned asset from Core's manifest.
#   - an officialSource starting with https://github.com/<owner>/<repo>/releases/download/<tag>/<file>
#     is already a direct asset URL (libpcre3).
#   - a https://github.com/<owner>/<repo>/releases/tag/<tag> source resolves to
#     .../releases/download/<tag>/<asset> (z3, nim, elan).
# Anything else is refused (no guessed URL).
runtime_contract_asset_url() {
  local source="${1:-}" asset="${2:-}"
  [ -n "$source" ] && [ -n "$asset" ] || return 1
  case "$source" in
    https://github.com/*/releases/download/*)
      printf '%s\n' "$source"
      ;;
    https://github.com/*/releases/tag/*)
      local prefix="${source/\/releases\/tag\//\/releases\/download\/}"
      printf '%s/%s\n' "$prefix" "$asset"
      ;;
    *) return 1 ;;
  esac
}

# runtime_contract_asset_name <asset-string>
# The manifest asset strings may carry a human parenthetical annotation (nim:
# "nim-2.2.10-linux_x64.tar.xz (pinned ...)"; lean: "elan-x86_64-unknown-linux-gnu.tar.gz (v4.5.0 installer)").
# The actual file name is the first whitespace-delimited token; reject it if
# it does not look like a plain file name.
runtime_contract_asset_name() {
  local raw="${1:-}" name
  [ -n "$raw" ] || return 1
  name="${raw%% *}"
  case "$name" in
    ""|*/*|*..*) return 1 ;;
  esac
  printf '%s\n' "$name"
}

# runtime_bootstrap <runtime-dir> <contract-json> <platform-id>
#                              <diag-dir>
# Provisions the REQUIRED runtime components from the verified Core contract
# into <runtime-dir> (and, for libpcre3 only when absent on the host, the
# system library directory) and writes:
#   <diag-dir>/runtime-bootstrap.json  (structured summary, always written)
#   <runtime-dir>/runtime-env.sh       (shell 'export NAME=value' lines for
#                                       the caller to source; process-local)
# Returns 0 when every actionable REQUIRED component is provisioned or
# already present; nonzero on any fail-closed error (the caller surfaces the
# summary and lets Core preflight decide). Never touches the subject tree.
runtime_bootstrap() {
  local runtime_dir="${1:-}" contract_file="${2:-}"
  local platform_id="${3:-linux-x86_64}" diag_dir="${4:-}"
  local summary="$diag_dir/runtime-bootstrap.json"
  local env_file="$runtime_dir/runtime-env.sh"
  local status="ok" detail="" component_count=0 provisioned_count=0
  local components_json="[]" contract_sha256=""

  mkdir -p "$runtime_dir"
  : > "$env_file"

  write_bootstrap_summary() {
    jq -n \
      --arg status "$status" \
      --arg detail "$detail" \
      --arg contract_sha256 "$contract_sha256" \
      --argjson components "$components_json" \
      --arg env_file "$env_file" \
      --argjson provisioned "$provisioned_count" \
      --argjson total "$component_count" \
      '{
        schemaVersion: "axiom.github.runtime-bootstrap.v1",
        status: $status,
        detail: $detail,
        contractSha256: $contract_sha256,
        provisionedCount: $provisioned,
        componentCount: $total,
        runtimeDir: $env_file,
        components: $components
      }' > "$summary"
  }

  if [ -f "$contract_file" ]; then
    contract_sha256="$(sha256sum "$contract_file" | awk '{print $1}')"
  fi

  if ! runtime_contract_validate "$contract_file"; then
    status="refused"
    detail="runtime contract is missing or not a supported axiom.runtime-contract.v1 document"
    write_bootstrap_summary
    return 1
  fi
  if ! runtime_contract_platform_supported "$contract_file" "$platform_id"; then
    status="refused"
    detail="runtime contract does not declare platform $platform_id"
    write_bootstrap_summary
    return 1
  fi

  local component name requirement version_match source asset_raw asset_name asset_digest
  component_count="$(jq -r '.components | length' "$contract_file")"
  local items_tmp
  items_tmp="$(mktemp)"
  : > "$items_tmp"

  # Record CONDITIONAL components explicitly as skipped (not selected by this
  # adapter; no lane derivation is attempted) so the diagnostic artifact stays
  # truthful about what was not provisioned.
  while IFS= read -r component; do
    [ -n "$component" ] || continue
    name="$(jq -r '.name' <<<"$component")"
    requirement="$(jq -r '.requirement' <<<"$component")"
    jq -cn --arg name "$name" --arg req "$requirement" \
      '{name:$name, requirement:$req, action:"skipped", reason:"conditional lane not selected by adapter"}' \
      >> "$items_tmp"
  done < <(jq -c '.components[] | select(.requirement == "CONDITIONAL")' "$contract_file")

  # Walk REQUIRED components only (CONDITIONAL lanes are not selected by this
  # adapter today; NOT_REQUIRED is never touched).
  while IFS= read -r component; do
    [ -n "$component" ] || continue
    name="$(jq -r '.name' <<<"$component")"
    requirement="$(jq -r '.requirement' <<<"$component")"
    version_match="$(jq -r '.versionMatch' <<<"$component")"
    source="$(jq -r '.officialSource' <<<"$component")"
    asset_raw="$(jq -r '.sha256[0].asset // ""' <<<"$component")"
    asset_digest="$(jq -r '.sha256[0].digest // ""' <<<"$component")"

    case "$name" in
      git)
        if command -v git >/dev/null 2>&1; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"present", reason:"git found on PATH"}' \
            >> "$items_tmp"
          provisioned_count=$((provisioned_count + 1))
        else
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"git not found on PATH"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }git not found on PATH"
        fi
        ;;
      libpcre3)
        if command -v ldconfig >/dev/null 2>&1 && ldconfig -p 2>/dev/null | grep -q 'libpcre\.so\.3'; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"present", reason:"libpcre.so.3 already visible to ldconfig"}' \
            >> "$items_tmp"
          provisioned_count=$((provisioned_count + 1))
          continue
        fi
        if [ "$version_match" != "ldconfig-presence" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"unsupported versionMatch for libpcre3"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 has unsupported versionMatch"
          continue
        fi
        if [ -z "$asset_digest" ] || [ -z "$asset_raw" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"libpcre3 contract lacks a pinned sha256 asset"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 contract lacks a pinned sha256 asset"
          continue
        fi
        local pcre_url pcre_deb pcre_stage pcre_real member src has_priv="false"
        if [ "$(id -u)" = "0" ] || sudo -n true 2>/dev/null; then
          has_priv="true"
        fi
        if [ "$has_priv" != "true" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"libpcre3 absent and no root/sudo privilege to materialize the pinned package; Core preflight will report NOT_READY"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 absent and no root/sudo privilege (Core preflight will fail closed)"
          continue
        fi
        if ! pcre_url="$(runtime_contract_asset_url "$source" "$(runtime_contract_asset_name "$asset_raw")")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"libpcre3 officialSource is not a recognizable release asset URL"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 officialSource is not usable"
          continue
        fi
        pcre_deb="$runtime_dir/$(basename "${pcre_url%%\?*}")"
        if ! curl -fsSL --connect-timeout 15 --max-time 60 --retry 3 --retry-delay 2 -o "$pcre_deb" "$pcre_url"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"libpcre3 pinned asset download failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 pinned asset download failed"
          continue
        fi
        local actual
        actual="$(sha256sum "$pcre_deb" | awk '{print $1}')"
        if [ "$actual" != "$asset_digest" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$asset_digest" --arg got "$actual" \
            '{name:$name, requirement:$req, action:"blocked", reason:("libpcre3 sha256 mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 sha256 mismatch"
          continue
        fi
        pcre_stage="$runtime_dir/libpcre3-stage"
        pcre_real="/usr/lib/x86_64-linux-gnu"
        rm -rf "$pcre_stage"
        mkdir -p "$pcre_stage"
        if ! dpkg-deb -x "$pcre_deb" "$pcre_stage"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"libpcre3 staged extraction failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 staged extraction failed"
          continue
        fi
        local copy_ok="true"
        for member in libpcre.so.3.13.3 libpcre.so.3 libpcreposix.so.3.13.3 libpcreposix.so.3; do
          src="$(find "$pcre_stage" -name "$member" -print -quit)"
          if [ -z "$src" ]; then
            copy_ok="false"
            break
          fi
          if [ "$(id -u)" = "0" ]; then
            cp -a "$src" "$pcre_real/$member" || copy_ok="false"
          else
            sudo cp -a "$src" "$pcre_real/$member" || copy_ok="false"
          fi
        done
        if [ "$copy_ok" = "true" ]; then
          if [ "$(id -u)" = "0" ]; then ldconfig || copy_ok="false"; else sudo ldconfig || copy_ok="false"; fi
        fi
        if [ "$copy_ok" = "true" ] && ldconfig -p 2>/dev/null | grep -q 'libpcre\.so\.3'; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg source_url "$pcre_url" \
            '{name:$name, requirement:$req, action:"provisioned", reason:"pinned libpcre3 materialized into /usr/lib/x86_64-linux-gnu and ldconfig refreshed", source:$source_url}' \
            >> "$items_tmp"
          provisioned_count=$((provisioned_count + 1))
        else
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"libpcre3 materialization failed or ldconfig still cannot see libpcre.so.3"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }libpcre3 materialization failed"
        fi
        ;;
      z3)
        local z3_url z3_asset z3_extract z3_bin
        if [ "$version_match" != "output-contains" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"z3 has unsupported versionMatch"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 has unsupported versionMatch"
          continue
        fi
        if [ -z "$asset_digest" ] || [ -z "$asset_raw" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"z3 contract lacks a pinned sha256 asset"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 contract lacks a pinned sha256 asset"
          continue
        fi
        if ! asset_name="$(runtime_contract_asset_name "$asset_raw")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"z3 asset name is not a safe file name"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 asset name is not safe"
          continue
        fi
        if ! z3_url="$(runtime_contract_asset_url "$source" "$asset_name")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"z3 officialSource is not a recognizable release asset URL"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 officialSource is not usable"
          continue
        fi
        z3_asset="$runtime_dir/$asset_name"
        if ! curl -fsSL --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 2 -o "$z3_asset" "$z3_url"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"z3 pinned asset download failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 pinned asset download failed"
          continue
        fi
        local z3_actual
        z3_actual="$(sha256sum "$z3_asset" | awk '{print $1}')"
        if [ "$z3_actual" != "$asset_digest" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$asset_digest" --arg got "$z3_actual" \
            '{name:$name, requirement:$req, action:"blocked", reason:("z3 sha256 mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 sha256 mismatch"
          continue
        fi
        z3_extract="$runtime_dir/z3-extract"
        rm -rf "$z3_extract"
        mkdir -p "$z3_extract"
        if ! unzip -q -o "$z3_asset" -d "$z3_extract"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"z3 archive extraction failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 archive extraction failed"
          continue
        fi
        z3_bin="$(find "$z3_extract" -type f -name z3 -path '*/bin/z3' -print -quit)"
        if [ -z "$z3_bin" ] || [ ! -f "$z3_bin" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"z3 binary not found in extracted archive"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }z3 binary not found in archive"
          continue
        fi
        chmod +x "$z3_bin"
        # Export both the Core-resolved AXIOM_Z3_PATH and the binary directory
        # on PATH: Core's preflight/solver code resolves AXIOM_Z3_PATH first,
        # while some prove sub-paths fall back to a bare `z3` lookup on PATH.
        # Both point at the same manifest-verified binary extracted into the
        # temp runtime directory.
        local z3_dir
        z3_dir="$(dirname "$z3_bin")"
        printf 'export AXIOM_Z3_PATH=%q\n' "$z3_bin" >> "$env_file"
        printf 'export PATH=%q:"$PATH"\n' "$z3_dir" >> "$env_file"
        jq -cn --arg name "$name" --arg req "$requirement" --arg source_url "$z3_url" --arg path "$z3_bin" \
          '{name:$name, requirement:$req, action:"provisioned", reason:"pinned z3 extracted; AXIOM_Z3_PATH exported", source:$source_url, path:$path}' \
          >> "$items_tmp"
        provisioned_count=$((provisioned_count + 1))
        ;;
      *)
        jq -cn --arg name "$name" --arg req "$requirement" \
          '{name:$name, requirement:$req, action:"blocked", reason:"adapter has no provisioning recipe for this required component"}' \
          >> "$items_tmp"
        status="blocked"
        detail="${detail:+$detail; }$name has no provisioning recipe"
        ;;
    esac
  done < <(jq -c '.components[] | select(.requirement == "REQUIRED")' "$contract_file")

  components_json="$(jq -s '.' "$items_tmp")"
  rm -f "$items_tmp"
  write_bootstrap_summary
  [ "$status" = "ok" ]
}
