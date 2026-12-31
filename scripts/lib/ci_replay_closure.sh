#!/usr/bin/env bash
# Subject replay dependency closure resolver.
#
# The counterexample-replay lane compiles the stamped Nim harness against the
# subject checkout and its dependency stack. The closure is a property of the
# SUBJECT, so it is derived from the subject's own lock file instead of a
# hand-maintained pin list:
#   - Nim: `nix/libp2p.lock` (a Nimble lockfile, schema version 2:
#     `packages.<name>.{version,vcsRevision,url,downloadMethod,dependencies}`),
#     else `nimble.lock` at the subject root, else `*.nimble` `requires` only
#     when no lock exists (recorded as `subject-nimble-requires`; the requires
#     carry no pinned revisions, so they are reported truthfully and never
#     staged, and never resolved to "latest").
#   - Rust: `Cargo.lock` (version 3/4): git dependencies are staged at the
#     recorded full 40-hex revision; registry crates are vendored with
#     `cargo vendor --locked` (fail closed when cargo or Cargo.toml is absent).
# Every staged git package is checked out at its pinned full 40-hex revision
# and its HEAD is verified before the roots are exported. A lock entry that is
# not a 40-hex commit is a hard error, never a silent skip.
#
# The file is split into a pure parsing half and an I/O staging half so the
# parsing rules are unit-tested without network access.

# ---------------------------------------------------------------------------
# Pure: parsing and reporting
# ---------------------------------------------------------------------------

# replay_closure_nim_lock_path <subject-dir>
# Prints the subject-relative Nim lock path: `nix/libp2p.lock` first, then
# `nimble.lock` at the subject root. Returns 1 when neither exists.
replay_closure_nim_lock_path() {
  local subject_dir="${1:-}" candidate
  for candidate in nix/libp2p.lock nimble.lock; do
    if [ -f "$subject_dir/$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# replay_closure_nim_lock_resolve <lock-json>
# Pure parser for a Nimble schema-version-2 lockfile. Prints tab-separated
# records in lock order, one per package:
#   <name>\t<vcsRevision>\t<url>\t<downloadMethod>
# The compiler toolchain package `nim` is validated but not printed: the
# runtime contract provisions the pinned Nim compiler, so it is never staged
# as a module root.
# Returns nonzero (with a diagnostic on stderr) when the lock is malformed or
# any package entry is not stageable:
#   - document is not JSON or `version` != 2
#   - `packages` missing / not an object / empty
#   - entry lacks a string `url`, `downloadMethod` != "git", or a
#     `vcsRevision` that is not a full 40-hex commit
# A package entry that fails validation fails the whole lock (fail closed);
# it is never skipped, so a partial closure can never be built.
replay_closure_nim_lock_resolve() {
  local lock="${1:-}" err
  if [ ! -f "$lock" ]; then
    printf 'replay closure: Nim lock file not found: %s\n' "$lock" >&2
    return 1
  fi
  err="$(jq -r '
    def hex40: type == "string" and test("^[0-9a-f]{40}$");
    def show: if . == null then "missing" else tostring end;
    if (type != "object") then "Nim lock is not a JSON object"
    elif .version != 2 then "unsupported Nim lock schema version: \(.version | show) (expected 2)"
    elif (.packages | type) != "object" then "Nim lock has no packages object"
    elif (.packages | length) == 0 then "Nim lock declares no packages"
    else
      [ .packages | to_entries[] |
        if (.value | type) != "object" then
          "package \(.key): entry is not an object"
        elif (.value.vcsRevision | hex40 | not) then
          "package \(.key): vcsRevision is not a full 40-hex commit: \(.value.vcsRevision | show)"
        elif (.value.url | type) != "string" or (.value.url | length) == 0 then
          "package \(.key): url is missing"
        elif .value.downloadMethod != "git" then
          "package \(.key): unsupported downloadMethod \(.value.downloadMethod | show) (only git is stageable)"
        else empty end
      ] | join("; ")
    end
  ' "$lock" 2>/dev/null || true)"
  if [ -n "$err" ]; then
    printf 'replay closure: %s\n' "$err" >&2
    return 1
  fi
  jq -er '.packages | to_entries[] | select(.key != "nim")
    | [.key, .value.vcsRevision, .value.url, .value.downloadMethod] | @tsv' "$lock"
}

# replay_closure_nimble_requires <nimble-file>
# Fallback only: prints the package names from `requires "..."` string
# literals of a .nimble file as one tab-separated line (comments cut, the
# toolchain name `nim` skipped, URL specs reduced to the last path segment
# without `.git`). The requires carry NO pinned revision, so they are
# diagnostic only and are never staged.
replay_closure_nimble_requires() {
  local nimble="${1:-}"
  [ -f "$nimble" ] || return 1
  awk '
    function add_segment(seg,   s, name) {
      s = seg
      gsub(/^[ \t]+|[ \t]+$/, "", s)
      if (s == "") return
      sub(/[ \t].*$/, "", s)
      sub(/^https?:\/\/.*\//, "", s)
      sub(/\.git$/, "", s)
      name = s
      if (name == "" || name == "nim") return
      if (!(name in seen)) { seen[name] = 1; out = out (out == "" ? "" : "\t") name }
    }
    { sub(/\r$/, ""); src = src "\n" $0 }
    END {
      buf = src
      gsub(/#[^\n]*/, "", buf)
      gsub(/\n/, " ", buf)
      # Walk every `requires` statement; its operand list is a comma separated
      # run of quoted strings, possibly spanning several lines.
      while (match(buf, /(^|[^A-Za-z0-9_])requires[ \t(]+"/)) {
        rest = substr(buf, RSTART + RLENGTH - 1)
        buf = substr(buf, RSTART + RLENGTH)
        while (rest ~ /^"/) {
          q2 = index(substr(rest, 2), "\"")
          if (q2 == 0) break
          add_segment(substr(rest, 2, q2 - 1))
          rest = substr(rest, q2 + 2)
          sub(/^[ \t]*,[ \t]*/, "", rest)
          if (rest !~ /^"/) break
        }
      }
      if (out != "") print out
    }
  ' "$nimble"
}

# replay_closure_cargo_lock_resolve <Cargo.lock>
# Pure parser for Cargo.lock (version 3/4 `[[package]]` TOML). Prints one
# tab-separated record per dependency package (the root package, i.e. the
# `[[package]]` block without `source`, is skipped) in lock order:
#   <name>\t<version>\tregistry|git|other\t<source>
# where <source> is the recorded `source = "..."` value verbatim (for a git
# dependency: `git+<url>[?<query>]#<rev>`). Exits nonzero when the file is
# missing or declares no dependency package.
replay_closure_cargo_lock_resolve() {
  local lock="${1:-}"
  if [ ! -f "$lock" ]; then
    printf 'replay closure: Cargo.lock not found: %s\n' "$lock" >&2
    return 1
  fi
  awk '
    function flush() {
      if (in_pkg && name != "" && source != "") {
        if (source ~ /^git\+/) kind = "git"
        else if (source ~ /^registry\+/) kind = "registry"
        else kind = "other"
        print name "\t" version "\t" kind "\t" source
        count++
      }
      name = ""; version = ""; source = ""
    }
    BEGIN { in_pkg = 0; count = 0 }
    { sub(/\r$/, "") }
    /^[ \t]*\[\[package\]\][ \t]*$/ { flush(); in_pkg = 1; next }
    /^[ \t]*\[/ { flush(); in_pkg = 0; next }
    in_pkg && /^[ \t]*name[ \t]*=/ { v = $0; sub(/^[^=]*=[ \t]*/, "", v); gsub(/^"|"[ \t]*$/, "", v); name = v }
    in_pkg && /^[ \t]*version[ \t]*=/ { v = $0; sub(/^[^=]*=[ \t]*/, "", v); gsub(/^"|"[ \t]*$/, "", v); version = v }
    in_pkg && /^[ \t]*source[ \t]*=/ { v = $0; sub(/^[^=]*=[ \t]*/, "", v); gsub(/^"|"[ \t]*$/, "", v); source = v }
    END {
      flush()
      if (count == 0) {
        print "replay closure: Cargo.lock declares no dependency packages" > "/dev/stderr"
        exit 1
      }
    }
  ' "$lock"
}

# replay_closure_cargo_git_rev <source>
# Prints the 40-hex revision recorded in a Cargo git source string
# (`git+<url>?<query>#<rev>`) or fails when it is not a full 40-hex oid. A
# short or missing rev is a hard error: git dependencies are never staged at
# a branch or "latest".
replay_closure_cargo_git_rev() {
  local source="${1:-}" rev
  case "$source" in
    *'#'*) ;;
    *) printf 'replay closure: Cargo git source has no pinned revision: %s\n' "$source" >&2; return 1 ;;
  esac
  rev="${source##*#}"
  [[ "$rev" =~ ^[0-9a-f]{40}$ ]] \
    || { printf 'replay closure: Cargo git revision is not a full 40-hex commit: %s\n' "$rev" >&2; return 1; }
  printf '%s\n' "$rev"
}

# ---------------------------------------------------------------------------
# I/O: staging
# ---------------------------------------------------------------------------

# replay_closure_stage_git_checkout <name> <url> <rev> <dest>
# Stages one git dependency at exact pinned revision <rev> (full 40-hex):
#   git init + remote add origin + fetch --depth=1 <rev> + checkout FETCH_HEAD
# verifies `rev-parse HEAD` equals <rev>, and initializes submodules when
# `.gitmodules` is present. On failure sets REPLAY_CLOSURE_ERROR and returns 1.
REPLAY_CLOSURE_ERROR=""
replay_closure_stage_git_checkout() {
  local name="${1:-}" url="${2:-}" rev="${3:-}" dest="${4:-}" actual
  REPLAY_CLOSURE_ERROR=""
  case "$name" in
    ""|*/*|*..*|*[!A-Za-z0-9_.-]*)
      REPLAY_CLOSURE_ERROR="package name is not a safe directory name: $name"; return 1 ;;
  esac
  [[ "$rev" =~ ^[0-9a-f]{40}$ ]] \
    || { REPLAY_CLOSURE_ERROR="$name revision is not a full 40-hex commit: $rev"; return 1; }
  [ -n "$dest" ] || { REPLAY_CLOSURE_ERROR="$name has an empty staging destination"; return 1; }
  if [ -e "$dest" ]; then
    REPLAY_CLOSURE_ERROR="duplicate package name in lock: $name"; return 1
  fi
  git init -q "$dest" || { REPLAY_CLOSURE_ERROR="git init failed for $name"; return 1; }
  git -C "$dest" remote add origin "$url" \
    || { REPLAY_CLOSURE_ERROR="failed to configure origin for $name ($url)"; return 1; }
  if ! git -C "$dest" fetch -q --depth=1 origin "$rev" 2>/dev/null \
    && ! git -C "$dest" fetch -q origin "$rev" 2>/dev/null; then
    REPLAY_CLOSURE_ERROR="failed to fetch $name at $rev from $url"
    return 1
  fi
  git -C "$dest" checkout -q FETCH_HEAD \
    || { REPLAY_CLOSURE_ERROR="failed to check out $name at $rev"; return 1; }
  actual="$(git -C "$dest" rev-parse --verify HEAD 2>/dev/null || true)"
  if [ "$actual" != "$rev" ]; then
    REPLAY_CLOSURE_ERROR="staged $name HEAD $actual != locked $rev"
    return 1
  fi
  if [ -f "$dest/.gitmodules" ]; then
    git -C "$dest" submodule update --init --recursive --depth=1 >/dev/null 2>&1 || {
      REPLAY_CLOSURE_ERROR="$name submodule update failed (.gitmodules)"; return 1; }
  fi
  return 0
}

# replay_closure_stage <subject-dir> <deps-dir> <summary-json>
# Derives the subject's declaration, stages every dependency at its locked
# 40-hex revision (git deps) or vendors registry crates (Cargo.lock ->
# `cargo vendor --locked`) under <deps-dir>, verifies every staged git HEAD
# equals the pin, writes the diagnostic summary JSON (source, status, detail,
# derivedFrom, packages), and prints the ':'-joined roots in lock order
# (deduplicated).
# Returns:
#   0  staged; stdout is the non-empty roots string
#   1  no declaration / unsupported / malformed / staging failure; the summary
#      is written with status=missing|unpinned|unsupported|invalid|failed and
#      a diagnostic detail. A missing declaration is never replaced by
#      "latest".
replay_closure_stage() {
  local subject_dir="${1:-}" deps_dir="${2:-}" summary="${3:-}"
  local subject_commit lock_rel="" source="" status="missing" detail=""
  local dep_paths="" packages_json="[]" lock_sha="" err_detail="" f nimble="" resolved
  subject_commit="$(git -C "$subject_dir" rev-parse --verify HEAD 2>/dev/null || true)"
  [[ "$subject_commit" =~ ^[0-9a-f]{40}$ ]] || subject_commit=""

  # write_summary <lock-path> <derived-commit> <packages-json> <lock-sha256>
  write_summary() {
    jq -n \
      --arg source "$source" \
      --arg status "$status" \
      --arg detail "$detail" \
      --arg path "${1:-}" \
      --arg commit "${2:-}" \
      --argjson packages "${3:-[]}" \
      --arg sha "${4:-}" \
      '{
        source: $source,
        status: $status,
        detail: $detail,
        derivedFrom: (if $path != "" then
          {path: $path,
           commit: ($commit | if length > 0 then . else null end),
           sha256: ($sha | if length > 0 then . else null end)}
        else null end),
        packages: $packages
      }' > "$summary"
  }

  # prepare_deps_dir: reset and create the staging root, refusing dangerous
  # locations. Returns nonzero (with status/detail set) when the path is unsafe.
  prepare_deps_dir() {
    case "$deps_dir" in
      ""|"/"|"."|".."|*$'\n'*)
        status="failed"; detail="refusing to stage into '$deps_dir'"; return 1 ;;
    esac
    rm -rf "$deps_dir"
    mkdir -p "$deps_dir" || { status="failed"; detail="cannot create staging dir: $deps_dir"; return 1; }
    return 0
  }

  if [ -z "$subject_commit" ]; then
    source="none"; status="missing"
    detail="subject checkout is not a git repository with a 40-hex HEAD commit"
    write_summary
    return 1
  fi

  # --- Nim: nix/libp2p.lock or nimble.lock (Nimble lock schema version 2) ----
  if lock_rel="$(replay_closure_nim_lock_path "$subject_dir")"; then
    source="subject-lock"
    lock_sha="$(sha256sum "$subject_dir/$lock_rel" | awk '{print $1}')"
    if ! resolved="$(replay_closure_nim_lock_resolve "$subject_dir/$lock_rel" 2>"$summary.err")"; then
      err_detail="$(tr '\n' ' ' < "$summary.err" | sed 's/[[:space:]]*$//')"
      rm -f "$summary.err"
      status="invalid"
      detail="Nim lock $lock_rel is malformed or has a non-40-hex/unsupported entry${err_detail:+: $err_detail}"
      write_summary "$lock_rel" "$subject_commit" "[]" "$lock_sha"
      return 1
    fi
    rm -f "$summary.err"
    prepare_deps_dir || { write_summary "$lock_rel" "$subject_commit" "[]" "$lock_sha"; return 1; }
    packages_json="["
    local first=1 name rev url _method dest
    while IFS=$'\t' read -r name rev url _method; do
      [ -n "$name" ] || continue
      dest="$deps_dir/$name"
      if ! replay_closure_stage_git_checkout "$name" "$url" "$rev" "$dest"; then
        status="$(case "$REPLAY_CLOSURE_ERROR" in
          *"not a safe directory name"*|*"duplicate package name"*|*"not a full 40-hex commit"*) echo invalid ;;
          *) echo failed ;;
        esac)"
        detail="$REPLAY_CLOSURE_ERROR"
        write_summary "$lock_rel" "$subject_commit" "[]" "$lock_sha"
        return 1
      fi
      dep_paths="${dep_paths:+$dep_paths:}$dest"
      if [ "$first" -eq 1 ]; then first=0; else packages_json="$packages_json,"; fi
      packages_json="$packages_json$(jq -cn --arg name "$name" --arg rev "$rev" --arg url "$url" --arg path "$dest" \
        '{name: $name, kind: "git", revision: $rev, url: $url, path: $path}')"
    done <<< "$resolved"
    packages_json="$packages_json]"
    if [ -z "$dep_paths" ]; then
      status="invalid"; detail="Nim lock $lock_rel declared no stageable packages"
      write_summary "$lock_rel" "$subject_commit" "[]" "$lock_sha"
      return 1
    fi
    status="staged"
    detail="staged $(jq 'length' <<<"$packages_json") packages from $lock_rel at locked 40-hex revisions"
    write_summary "$lock_rel" "$subject_commit" "$packages_json" "$lock_sha"
    printf '%s' "$dep_paths"
    return 0
  fi

  # --- Rust: Cargo.lock (git deps at the recorded rev, registry crates via
  # `cargo vendor --locked`) ------------------------------------------------
  if [ -f "$subject_dir/Cargo.lock" ]; then
    source="subject-lock"
    lock_sha="$(sha256sum "$subject_dir/Cargo.lock" | awk '{print $1}')"
    if ! resolved="$(replay_closure_cargo_lock_resolve "$subject_dir/Cargo.lock" 2>"$summary.err")"; then
      err_detail="$(tr '\n' ' ' < "$summary.err" | sed 's/[[:space:]]*$//')"
      rm -f "$summary.err"
      status="invalid"
      detail="Cargo.lock is malformed or declares no dependency packages${err_detail:+: $err_detail}"
      write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"
      return 1
    fi
    rm -f "$summary.err"
    prepare_deps_dir || { write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1; }
    local cname cver ckind csource crecond cgit croot curl cdest safe_ver registry_count=0
    local registry_paths=""
    # First pass: validate every record and stage git dependencies at the
    # recorded 40-hex revision.
    while IFS=$'\t' read -r cname cver ckind csource; do
      [ -n "$cname" ] || continue
      case "$cname" in
        ""|*/*|*..*|*[!A-Za-z0-9_.-]*)
          status="invalid"; detail="Cargo package name is not a safe directory name: $cname"
          write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1 ;;
      esac
      case "$ckind" in
        git)
          if ! crecond="$(replay_closure_cargo_git_rev "$csource" 2>/dev/null)"; then
            status="invalid"; detail="Cargo git dependency $cname does not pin a full 40-hex revision: $csource"
            write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1
          fi
          curl="${csource#git+}"
          curl="${curl%%#*}"
          curl="${curl%%\?*}"
          safe_ver="${cver//[^A-Za-z0-9_.-]/_}"
          cdest="$deps_dir/${cname}-${safe_ver}"
          if ! replay_closure_stage_git_checkout "$cname" "$curl" "$crecond" "$cdest"; then
            status="$(case "$REPLAY_CLOSURE_ERROR" in
              *"not a safe directory name"*|*"duplicate package name"*|*"not a full 40-hex commit"*) echo invalid ;;
              *) echo failed ;;
            esac)"
            detail="Cargo git dependency: $REPLAY_CLOSURE_ERROR"
            write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1
          fi
          ;;
        registry)
          registry_count=$((registry_count + 1))
          ;;
        *)
          status="invalid"; detail="Cargo dependency $cname has an unsupported source: $csource"
          write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1 ;;
      esac
    done <<< "$resolved"
    if [ "$registry_count" -gt 0 ]; then
      if ! command -v cargo >/dev/null 2>&1; then
        status="failed"
        detail="Cargo.lock declares $registry_count registry crates but cargo is not available to run cargo vendor"
        write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1
      fi
      if [ ! -f "$subject_dir/Cargo.toml" ]; then
        status="failed"
        detail="Cargo.lock declares $registry_count registry crates but Cargo.toml is missing at the subject root"
        write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1
      fi
      # `cargo vendor --locked` reads the subject's manifest and adjacent
      # lockfile as-is and fails if either would change.
      croot="$deps_dir/cargo-vendor"
      if ! cargo vendor --locked --manifest-path "$subject_dir/Cargo.toml" "$croot" \
           >/dev/null 2>"$summary.err"; then
        err_detail="$(tr '\n' ' ' < "$summary.err" | sed 's/[[:space:]]*$//')"
        rm -f "$summary.err"
        status="failed"; detail="cargo vendor --locked failed for Cargo.lock${err_detail:+: $err_detail}"
        write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1
      fi
      rm -f "$summary.err"
      registry_paths="$deps_dir/cargo-vendor"
      if [ ! -d "$registry_paths" ] || [ -z "$(find "$registry_paths" -mindepth 1 -maxdepth 2 -type f -print -quit 2>/dev/null)" ]; then
        status="failed"; detail="cargo vendor produced no files under $registry_paths"
        write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"; return 1
      fi
    fi
    # Second pass: build the packages/roots in lock order, deduplicated.
    packages_json="["
    local cfirst=1 cseen=""
    while IFS=$'\t' read -r cname cver ckind csource; do
      [ -n "$cname" ] || continue
      if [ "$ckind" = "git" ]; then
        crecond="$(replay_closure_cargo_git_rev "$csource")"
        curl="${csource#git+}"; curl="${curl%%#*}"; curl="${curl%%\?*}"
        cgit="${cname}-${cver//[^A-Za-z0-9_.-]/_}"
        croot="$deps_dir/$cgit"
        if [ "$cfirst" -eq 1 ]; then cfirst=0; else packages_json="$packages_json,"; fi
        packages_json="$packages_json$(jq -cn --arg name "$cname" --arg version "$cver" --arg rev "$crecond" \
          --arg url "$curl" --arg path "$deps_dir/$cgit" \
          '{name: $name, version: $version, kind: "git", revision: $rev, url: $url, path: $path}')"
      else
        croot="$registry_paths"
        if [ "$cfirst" -eq 1 ]; then cfirst=0; else packages_json="$packages_json,"; fi
        packages_json="$packages_json$(jq -cn --arg name "$cname" --arg version "$cver" --arg path "$croot" \
          '{name: $name, version: $version, kind: "registry", path: $path}')"
      fi
      case ":$cseen:" in
        *":$croot:"*) ;;
        *)
          cseen="${cseen:+$cseen:}$croot"
          dep_paths="${dep_paths:+$dep_paths:}$croot"
          ;;
      esac
    done <<< "$resolved"
    packages_json="$packages_json]"
    if [ -z "$dep_paths" ]; then
      status="invalid"; detail="Cargo.lock declared no stageable dependency roots"
      write_summary "Cargo.lock" "$subject_commit" "[]" "$lock_sha"
      return 1
    fi
    status="staged"
    detail="staged $(jq 'length' <<<"$packages_json") Cargo.lock dependency entries (git deps at recorded 40-hex revisions, registry crates via cargo vendor --locked)"
    write_summary "Cargo.lock" "$subject_commit" "$packages_json" "$lock_sha"
    printf '%s' "$dep_paths"
    return 0
  fi

  # --- Fallback: *.nimble requires (diagnostic only; unpinned) --------------
  for f in "$subject_dir"/*.nimble; do
    [ -f "$f" ] || continue
    nimble="$f"
    break
  done
  if [ -n "$nimble" ]; then
    source="subject-nimble-requires"
    status="unpinned"
    local req_names=""
    req_names="$(replay_closure_nimble_requires "$nimble" 2>/dev/null | tr '\t' ',' | sed 's/,/, /g')"
    detail="no Nim lock file (nix/libp2p.lock or nimble.lock); fell back to ${nimble##*/} requires${req_names:+ (${req_names})}, which carry no pinned revisions and are never staged"
    write_summary "${nimble#"$subject_dir"/}" "$subject_commit"
    return 1
  fi

  source="none"; status="missing"
  detail="no Nim lock file (nix/libp2p.lock or nimble.lock), no Cargo.lock, and no *.nimble requires in the subject checkout"
  write_summary
  return 1
}
