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
# Scope (honest, fail-closed):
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
#   - rust-lane (selected by the caller's lane; the adapter passes
#     `--lane rust-lane` to Core preflight when a Cargo subject or an explicit
#     runtime-lane input selects it): charon (pinned supply-pin tarball ->
#     charon + charon-driver extracted into the temp runtime dir, exported as
#     AXIOM_CHARON_BIN), rustup (pinned rustup-init archive -> isolated
#     RUSTUP_HOME/CARGO_HOME under the runtime dir, pinned nightly toolchain +
#     rustc-dev/llvm-tools/rust-src), lean (pinned elan installer -> isolated
#     ELAN_HOME + leanprover/lean4:v<expectedVersion>). Every asset digest is
#     read from the verified contract; nothing is trusted without the sha256.
#   - nim (selected by the replay lane derived from the contract when a
#     proposal's catalog spec stamps a replay harness): the pinned Nim archive
#     is downloaded, digest-checked, extracted into the temp runtime dir, and
#     its bin/ directory prepended to PATH; `nim --version` must contain the
#     contract expectedVersion. The subject's replay dependency roots are
#     resolved by ci_replay_closure.sh (override wins wholesale, else the
#     subject lock closure staged and verified, else a populated Nimble store)
#     and checked fail-closed before prove.
#   - Other CONDITIONAL components (for example lean/charon/rustup when only a
#     replay lane is selected): recorded as skipped so the diagnostic artifact
#     stays truthful.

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
                 . == "ldconfig-presence" or . == "not-required" or
                 . == "exact-line" or . == "rustup-toolchain";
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

# runtime_contract_lane_for_component <contract-json> <component-name>
# Prints one lane from the component's declared `requiredFor` that selects the
# component with the smallest number of additional CONDITIONAL components
# (lexicographic tie-break). This lets the adapter request a contract lane for
# a component the proposal run needs (for example `nim` for a replay-stamping
# spec) without hardcoding a Core lane or spec id. Exits nonzero when the
# component or its lanes are absent.
runtime_contract_lane_for_component() {
  local file="${1:-}" name="${2:-}" component lane
  [ -f "$file" ] || return 1
  component="$(runtime_contract_component "$file" "$name")" || return 1
  lane="$(jq -r --argjson comp "$component" '
    .components as $all |
    ($comp.requiredFor // []) as $rf |
    if ($rf | length) == 0 then empty else
      [ $rf[] as $lane |
        ($all | map(select(.requirement == "CONDITIONAL" and
          (((.requiredFor // []) | index($lane)) != null))) | length) as $cost |
        {lane: $lane, cost: $cost}
      ] | sort_by(.cost, .lane) | .[0].lane
    end
  ' "$file" 2>/dev/null || true)"
  [ -n "$lane" ] || return 1
  printf '%s\n' "$lane"
}

# runtime_contract_asset_url <official-source> <asset-name>
# Derives the official download URL for a pinned asset from Core's manifest.
#   - an officialSource starting with https://github.com/<owner>/<repo>/releases/download/<tag>/<file>
#     is already a direct asset URL (libpcre3).
#   - a https://github.com/<owner>/<repo>/releases/tag/<tag> source resolves to
#     .../releases/download/<tag>/<asset> (z3, nim, elan, charon).
#   - a pinned rustup-init archive URL on static.rust-lang.org is already the
#     direct binary URL (rustup component).
# Anything else is refused (no guessed URL).
runtime_contract_asset_url() {
  local source="${1:-}" asset="${2:-}"
  [ -n "$source" ] && [ -n "$asset" ] || return 1
  case "$source" in
    https://github.com/*/releases/download/*)
      printf '%s\n' "$source"
      ;;
    https://static.rust-lang.org/rustup/archive/*/rustup-init)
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
#                              <diag-dir> [lane[,lane...]]
# Provisions the REQUIRED runtime components plus the CONDITIONAL components
# selected by the requested lanes (comma-separated, when non-empty) from the
# verified Core contract into <runtime-dir> (and, for libpcre3 only when
# absent on the host, the system library directory) and writes:
#   <diag-dir>/runtime-bootstrap.json  (structured summary, always written)
#   <runtime-dir>/runtime-env.sh       (shell 'export NAME=value' lines for
#                                       the caller to source; process-local)
# Returns 0 when every selected component is provisioned or already present;
# nonzero on any fail-closed error (the caller surfaces the summary and lets
# Core preflight decide). Never touches the subject tree.
runtime_bootstrap() {
  local runtime_dir="${1:-}" contract_file="${2:-}"
  local platform_id="${3:-linux-x86_64}" diag_dir="${4:-}"
  local lane="${5:-}"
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
      --arg lane "$lane" \
      --argjson components "$components_json" \
      --arg env_file "$env_file" \
      --argjson provisioned "$provisioned_count" \
      --argjson total "$component_count" \
      '{
        schemaVersion: "axiom.github.runtime-bootstrap.v1",
        status: $status,
        detail: $detail,
        contractSha256: $contract_sha256,
        lane: (if $lane == "" then null else $lane end),
        lanes: ($lane | split(",") | map(select(length > 0))),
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
  local expected_version
  component_count="$(jq -r '.components | length' "$contract_file")"
  local items_tmp
  items_tmp="$(mktemp)"
  : > "$items_tmp"

  # Record CONDITIONAL components that the selected lane does not select as
  # skipped so the diagnostic artifact stays truthful about what was not
  # provisioned. With no lane (the historical invocation) every CONDITIONAL
  # component is skipped, exactly as before.
  while IFS= read -r component; do
    [ -n "$component" ] || continue
    name="$(jq -r '.name' <<<"$component")"
    requirement="$(jq -r '.requirement' <<<"$component")"
    jq -cn --arg name "$name" --arg req "$requirement" \
      '{name:$name, requirement:$req, action:"skipped", reason:"conditional lane not selected by adapter"}' \
      >> "$items_tmp"
  done < <(jq -c --arg lanes_csv "$lane" '
    ($lanes_csv | split(",") | map(select(length > 0))) as $lanes |
    .components[] | select(.requirement == "CONDITIONAL" and
      (($lanes | length) == 0 or
       (((.requiredFor // []) | map(select(. as $r | ($lanes | index($r)) != null)) | length) == 0)))
  ' "$contract_file")

  # Walk REQUIRED components and the CONDITIONAL components selected by the
  # requested lane (NOT_REQUIRED is never touched).
  while IFS= read -r component; do
    [ -n "$component" ] || continue
    name="$(jq -r '.name' <<<"$component")"
    requirement="$(jq -r '.requirement' <<<"$component")"
    version_match="$(jq -r '.versionMatch' <<<"$component")"
    source="$(jq -r '.officialSource' <<<"$component")"
    expected_version="$(jq -r '.expectedVersion // ""' <<<"$component")"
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
      charon)
        local charon_url charon_asset charon_dir charon_bin charon_driver charon_measured
        if [ "$version_match" != "exact-line" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"charon has unsupported versionMatch"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon has unsupported versionMatch"
          continue
        fi
        if [ -z "$asset_digest" ] || [ -z "$asset_raw" ] || [ -z "$expected_version" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"charon contract lacks a pinned sha256 asset or expected identity"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon contract lacks a pinned sha256 asset or expected identity"
          continue
        fi
        if ! asset_name="$(runtime_contract_asset_name "$asset_raw")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"charon asset name is not a safe file name"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon asset name is not safe"
          continue
        fi
        if ! charon_url="$(runtime_contract_asset_url "$source" "$asset_name")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"charon officialSource is not a recognizable release asset URL"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon officialSource is not usable"
          continue
        fi
        charon_asset="$runtime_dir/$asset_name"
        if ! curl -fsSL --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 2 -o "$charon_asset" "$charon_url"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"charon pinned asset download failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon pinned asset download failed"
          continue
        fi
        local charon_actual
        charon_actual="$(sha256sum "$charon_asset" | awk '{print $1}')"
        if [ "$charon_actual" != "$asset_digest" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$asset_digest" --arg got "$charon_actual" \
            '{name:$name, requirement:$req, action:"blocked", reason:("charon sha256 mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon sha256 mismatch"
          continue
        fi
        charon_dir="$runtime_dir/charon-bin"
        rm -rf "$charon_dir"
        mkdir -p "$charon_dir"
        if ! tar -xzf "$charon_asset" -C "$charon_dir" charon charon-driver; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"charon archive extraction failed (charon/charon-driver members)"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon archive extraction failed"
          continue
        fi
        charon_bin="$charon_dir/charon"
        charon_driver="$charon_dir/charon-driver"
        if [ ! -f "$charon_bin" ] || [ ! -f "$charon_driver" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"charon archive did not contain both charon and charon-driver"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon archive missing charon-driver"
          continue
        fi
        chmod 0755 "$charon_bin" "$charon_driver"
        charon_measured="$("$charon_bin" version 2>/dev/null | head -n 1 | tr -d '\r' || true)"
        if [ "$charon_measured" != "$expected_version" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$expected_version" --arg got "$charon_measured" \
            '{name:$name, requirement:$req, action:"blocked", reason:("charon identity mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }charon identity mismatch"
          continue
        fi
        printf 'export AXIOM_CHARON_BIN=%q\n' "$charon_bin" >> "$env_file"
        printf 'export PATH=%q:"$PATH"\n' "$charon_dir" >> "$env_file"
        jq -cn --arg name "$name" --arg req "$requirement" --arg source_url "$charon_url" --arg path "$charon_bin" --arg identity "$charon_measured" \
          '{name:$name, requirement:$req, action:"provisioned", reason:"pinned charon + charon-driver extracted; identity verified; AXIOM_CHARON_BIN exported", source:$source_url, path:$path, identity:$identity}' \
          >> "$items_tmp"
        provisioned_count=$((provisioned_count + 1))
        ;;
      rustup)
        local rustup_url rustup_init rustup_home cargo_home rustup_bin rustup_ok rustup_try rustup_log
        local rustup_toolchains rustup_components
        if [ "$version_match" != "rustup-toolchain" ] || [ -z "$expected_version" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"rustup has unsupported versionMatch or empty toolchain pin"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup has unsupported versionMatch"
          continue
        fi
        if [ -z "$asset_digest" ] || [ -z "$asset_raw" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"rustup contract lacks a pinned sha256 asset"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup contract lacks a pinned sha256 asset"
          continue
        fi
        if ! asset_name="$(runtime_contract_asset_name "$asset_raw")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"rustup asset name is not a safe file name"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup asset name is not safe"
          continue
        fi
        if ! rustup_url="$(runtime_contract_asset_url "$source" "$asset_name")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"rustup officialSource is not a recognizable pinned archive URL"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup officialSource is not usable"
          continue
        fi
        rustup_init="$runtime_dir/rustup-init"
        if ! curl -fsSL --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 2 -o "$rustup_init" "$rustup_url"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"rustup-init download failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup-init download failed"
          continue
        fi
        local rustup_actual
        rustup_actual="$(sha256sum "$rustup_init" | awk '{print $1}')"
        if [ "$rustup_actual" != "$asset_digest" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$asset_digest" --arg got "$rustup_actual" \
            '{name:$name, requirement:$req, action:"blocked", reason:("rustup-init sha256 mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup-init sha256 mismatch"
          continue
        fi
        rustup_home="$runtime_dir/rustup"
        cargo_home="$runtime_dir/cargo"
        rustup_log="$runtime_dir/rustup-install.log"
        rm -rf "$rustup_home" "$cargo_home"
        mkdir -p "$rustup_home" "$cargo_home"
        chmod 0755 "$rustup_init"
        rustup_ok="false"
        rustup_try=0
        while [ "$rustup_try" -lt 3 ]; do
          rustup_try=$((rustup_try + 1))
          if RUSTUP_HOME="$rustup_home" CARGO_HOME="$cargo_home" "$rustup_init" \
               -y --no-modify-path --profile minimal --default-toolchain "$expected_version" \
               > "$rustup_log" 2>&1; then
            rustup_ok="true"
            break
          fi
          sleep $((rustup_try * 5))
        done
        rustup_bin="$cargo_home/bin/rustup"
        if [ "$rustup_ok" != "true" ] || [ ! -x "$rustup_bin" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"pinned rustup-init failed to install the isolated toolchain"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup-init failed"
          continue
        fi
        rustup_ok="false"
        rustup_try=0
        while [ "$rustup_try" -lt 3 ]; do
          rustup_try=$((rustup_try + 1))
          if RUSTUP_HOME="$rustup_home" CARGO_HOME="$cargo_home" "$rustup_bin" \
               component add rustc-dev llvm-tools rust-src --toolchain "$expected_version" \
               >> "$rustup_log" 2>&1; then
            rustup_ok="true"
            break
          fi
          sleep $((rustup_try * 5))
        done
        rustup_toolchains="$(RUSTUP_HOME="$rustup_home" CARGO_HOME="$cargo_home" "$rustup_bin" toolchain list 2>/dev/null || true)"
        rustup_components="$(RUSTUP_HOME="$rustup_home" CARGO_HOME="$cargo_home" "$rustup_bin" component list --installed --toolchain "$expected_version" 2>/dev/null || true)"
        if [ "$rustup_ok" != "true" ] \
          || ! printf '%s\n' "$rustup_toolchains" | grep -q "^${expected_version}" \
          || ! printf '%s\n' "$rustup_components" | grep -q '^rustc-dev' \
          || ! printf '%s\n' "$rustup_components" | grep -q '^llvm-tools' \
          || ! printf '%s\n' "$rustup_components" | grep -q '^rust-src' \
          || ! RUSTUP_HOME="$rustup_home" CARGO_HOME="$cargo_home" "$rustup_bin" run "$expected_version" rustc --version >/dev/null 2>&1; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg toolchain "$expected_version" \
            '{name:$name, requirement:$req, action:"blocked", reason:("rustup toolchain " + $toolchain + " or its rustc-dev/llvm-tools/rust-src components are incomplete")}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }rustup toolchain/components incomplete"
          continue
        fi
        printf 'export RUSTUP_HOME=%q\n' "$rustup_home" >> "$env_file"
        printf 'export CARGO_HOME=%q\n' "$cargo_home" >> "$env_file"
        printf 'export PATH=%q:"$PATH"\n' "$cargo_home/bin" >> "$env_file"
        jq -cn --arg name "$name" --arg req "$requirement" --arg source_url "$rustup_url" --arg toolchain "$expected_version" --arg path "$rustup_bin" \
          '{name:$name, requirement:$req, action:"provisioned", reason:("pinned rustup-init installed isolated toolchain " + $toolchain + " with rustc-dev/llvm-tools/rust-src; RUSTUP_HOME/CARGO_HOME exported"), source:$source_url, path:$path, toolchain:$toolchain}' \
          >> "$items_tmp"
        provisioned_count=$((provisioned_count + 1))
        ;;
      nim)
        local nim_url nim_asset nim_extract nim_bin nim_bin_dir nim_measured nim_actual
        if [ "$version_match" != "output-contains" ] || [ -z "$expected_version" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"nim has unsupported versionMatch or empty expected version"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim has unsupported versionMatch"
          continue
        fi
        if [ -z "$asset_digest" ] || [ -z "$asset_raw" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"nim contract lacks a pinned sha256 asset"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim contract lacks a pinned sha256 asset"
          continue
        fi
        if ! asset_name="$(runtime_contract_asset_name "$asset_raw")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"nim asset name is not a safe file name"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim asset name is not safe"
          continue
        fi
        if ! nim_url="$(runtime_contract_asset_url "$source" "$asset_name")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"nim officialSource is not a recognizable release asset URL"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim officialSource is not usable"
          continue
        fi
        nim_asset="$runtime_dir/$asset_name"
        if ! curl -fsSL --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 2 -o "$nim_asset" "$nim_url"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"nim pinned asset download failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim pinned asset download failed"
          continue
        fi
        nim_actual="$(sha256sum "$nim_asset" | awk '{print $1}')"
        if [ "$nim_actual" != "$asset_digest" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$asset_digest" --arg got "$nim_actual" \
            '{name:$name, requirement:$req, action:"blocked", reason:("nim sha256 mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim sha256 mismatch"
          continue
        fi
        nim_extract="$runtime_dir/nim-extract"
        rm -rf "$nim_extract"
        mkdir -p "$nim_extract"
        if ! tar -xJf "$nim_asset" -C "$nim_extract"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"nim archive extraction failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim archive extraction failed"
          continue
        fi
        nim_bin="$(find "$nim_extract" -type f -path '*/bin/nim' -print -quit)"
        if [ -z "$nim_bin" ] || [ ! -f "$nim_bin" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"nim binary not found in extracted archive"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim binary not found in archive"
          continue
        fi
        chmod 0755 "$nim_bin"
        nim_bin_dir="$(dirname "$nim_bin")"
        nim_measured="$(PATH="$nim_bin_dir:$PATH" "$nim_bin" --version 2>&1 | head -n 1 | tr -d '\r' || true)"
        if ! grep -qF "$expected_version" <<< "$nim_measured"; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$expected_version" --arg got "$nim_measured" \
            '{name:$name, requirement:$req, action:"blocked", reason:("nim version mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }nim version mismatch"
          continue
        fi
        printf 'export PATH=%q:"$PATH"\n' "$nim_bin_dir" >> "$env_file"
        jq -cn --arg name "$name" --arg req "$requirement" --arg source_url "$nim_url" --arg path "$nim_bin" --arg version "$nim_measured" \
          '{name:$name, requirement:$req, action:"provisioned", reason:("pinned nim extracted and verified (" + $version + "); PATH updated"), source:$source_url, path:$path, version:$version}' \
          >> "$items_tmp"
        provisioned_count=$((provisioned_count + 1))
        ;;
      lean)
        local elan_tag elan_url elan_asset elan_install elan_home elan_init elan_version_output
        if [ "$version_match" != "output-contains" ] || [ -z "$expected_version" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"lean has unsupported versionMatch or empty expected version"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }lean has unsupported versionMatch"
          continue
        fi
        if [ -z "$asset_digest" ] || [ -z "$asset_raw" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"lean contract lacks a pinned sha256 asset"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }lean contract lacks a pinned sha256 asset"
          continue
        fi
        if ! asset_name="$(runtime_contract_asset_name "$asset_raw")"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"lean asset name is not a safe file name"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }lean asset name is not safe"
          continue
        fi
        elan_tag="$(printf '%s' "$asset_raw" | sed -n 's/.*(\(v[0-9][0-9A-Za-z.]*\) installer).*/\1/p')"
        if [ -z "$elan_tag" ]; then
          elan_tag="v4.5.0"
        fi
        elan_url="https://github.com/leanprover/elan/releases/download/$elan_tag/$asset_name"
        elan_asset="$runtime_dir/$asset_name"
        if ! curl -fsSL --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 2 -o "$elan_asset" "$elan_url"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"elan installer download failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }elan installer download failed"
          continue
        fi
        local elan_actual
        elan_actual="$(sha256sum "$elan_asset" | awk '{print $1}')"
        if [ "$elan_actual" != "$asset_digest" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$asset_digest" --arg got "$elan_actual" \
            '{name:$name, requirement:$req, action:"blocked", reason:("elan installer sha256 mismatch: expected " + $expected + " got " + $got)}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }elan installer sha256 mismatch"
          continue
        fi
        elan_install="$runtime_dir/elan-install"
        elan_home="$runtime_dir/elan"
        rm -rf "$elan_install" "$elan_home"
        mkdir -p "$elan_install" "$elan_home"
        if ! tar -xzf "$elan_asset" -C "$elan_install"; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"elan installer archive extraction failed"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }elan archive extraction failed"
          continue
        fi
        elan_init="$elan_install/elan-init"
        if [ ! -f "$elan_init" ]; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"elan-init not found in installer archive"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }elan-init missing"
          continue
        fi
        chmod 0755 "$elan_init"
        if ! ELAN_HOME="$elan_home" "$elan_init" -y --no-modify-path \
             --default-toolchain "leanprover/lean4:v$expected_version" > "$runtime_dir/elan-install.log" 2>&1; then
          jq -cn --arg name "$name" --arg req "$requirement" \
            '{name:$name, requirement:$req, action:"blocked", reason:"elan-init failed to install the pinned Lean toolchain"}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }elan-init failed"
          continue
        fi
        elan_version_output="$(ELAN_HOME="$elan_home" "$elan_home/bin/lake" --version 2>&1 || true)"
        if [ ! -x "$elan_home/bin/lake" ] || ! printf '%s\n' "$elan_version_output" | grep -qF "$expected_version"; then
          jq -cn --arg name "$name" --arg req "$requirement" --arg expected "$expected_version" \
            '{name:$name, requirement:$req, action:"blocked", reason:("Lean " + $expected + " (lake) is not usable after elan install")}' \
            >> "$items_tmp"
          status="blocked"
          detail="${detail:+$detail; }lean lake probe failed after install"
          continue
        fi
        printf 'export ELAN_HOME=%q\n' "$elan_home" >> "$env_file"
        printf 'export PATH=%q:"$PATH"\n' "$elan_home/bin" >> "$env_file"
        jq -cn --arg name "$name" --arg req "$requirement" --arg source_url "$elan_url" --arg version "$expected_version" --arg path "$elan_home/bin/lake" \
          '{name:$name, requirement:$req, action:"provisioned", reason:("pinned elan installed leanprover/lean4:v" + $version + " into isolated ELAN_HOME; ELAN_HOME exported"), source:$source_url, path:$path, version:$version}' \
          >> "$items_tmp"
        provisioned_count=$((provisioned_count + 1))
        ;;
      *)
        jq -cn --arg name "$name" --arg req "$requirement" \
          '{name:$name, requirement:$req, action:"blocked", reason:"adapter has no provisioning recipe for this selected component"}' \
          >> "$items_tmp"
        status="blocked"
        detail="${detail:+$detail; }$name has no provisioning recipe"
        ;;
    esac
  done < <(jq -c --arg lanes_csv "$lane" '
    ($lanes_csv | split(",") | map(select(length > 0))) as $lanes |
    .components[] | select(.requirement == "REQUIRED" or
      (.requirement == "CONDITIONAL" and
       (($lanes | length) > 0 and
        (((.requiredFor // []) | map(select(. as $r | ($lanes | index($r)) != null)) | length) > 0))))
  ' "$contract_file")

  components_json="$(jq -s '.' "$items_tmp")"
  rm -f "$items_tmp"
  write_bootstrap_summary
  [ "$status" = "ok" ]
}
