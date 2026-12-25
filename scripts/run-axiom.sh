#!/usr/bin/env bash
# Axiom GitHub Integration — release-pinned composite action runner.
#
# Responsibilities (platform integration only; no verification authority):
#   1. Download the pinned official Axiom release assets from Archright/Axiom.
#   2. Verify the tarball through the GitHub artifact attestation (trust root),
#      then bind manifest fields and the extracted ax binary to that root.
#   3. Run the bundled ax binary against the caller workspace as an external subject.
#   4. Project ax's documented exit code into Action outputs, a job summary, and
#      an "Axiom CI Diagnostic Artifact" directory.
#
# The Action never re-decides a verdict. It only projects Axiom's own exit state.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/exit_projection.sh
. "$SCRIPT_DIR/lib/exit_projection.sh"

DIAG_DIR=""
WORK_ROOT=""

write_output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
}

fail() {
  local msg="$*"
  echo "::error::$msg" >&2
  write_output exit-code ""
  write_output verdict "UNKNOWN"
  write_output report-path ""
  if [ -n "$DIAG_DIR" ] && [ -d "$DIAG_DIR" ]; then
    printf '%s\n' "$msg" > "$DIAG_DIR/adapter-error.txt"
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "## Axiom verification"
      echo ""
      echo "**Adapter error:** $msg"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 1
}

OUTPUTS_FINALIZED="false"

finalize_outputs() {
  if [ "$OUTPUTS_FINALIZED" = "true" ]; then return 0; fi
  OUTPUTS_FINALIZED="true"
  write_output exit-code "$1"
  write_output verdict "$2"
  write_output report-path "$3"
}

TAG="${INPUT_AXIOM_RELEASE_TAG:-}"
PROPOSALS_INPUT="${INPUT_PROPOSALS_PATH:-}"
ARTIFACT_NAME="${INPUT_ARTIFACT_NAME:-axiom-diagnostic}"

[ -n "$TAG" ] || fail "input axiom-release-tag is required"
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] \
  || fail "invalid axiom-release-tag '$TAG' (expected vX.Y.Z)"
[ -n "$PROPOSALS_INPUT" ] || fail "input proposals-path is required"
[ -n "$ARTIFACT_NAME" ] || fail "input artifact-name is empty"
case "$ARTIFACT_NAME" in
  *$'\n'*|*$'\r'*) fail "input artifact-name must not contain newlines" ;;
esac

# Supported runner platform (extension point: see docs/integration-contract.md).
RUNNER_OS="$(uname -s)"
RUNNER_ARCH="$(uname -m)"
[ "$RUNNER_OS" = "Linux" ] || fail "unsupported runner OS '$RUNNER_OS' (supported: linux-x86_64)"
[ "$RUNNER_ARCH" = "x86_64" ] || fail "unsupported runner architecture '$RUNNER_ARCH' (supported: linux-x86_64)"

for tool in curl tar sha256sum jq git gh; do
  command -v "$tool" >/dev/null 2>&1 || fail "required tool '$tool' not found on PATH"
done

WORKSPACE="${GITHUB_WORKSPACE:-$PWD}"
[ -d "$WORKSPACE" ] || fail "workspace directory not found: $WORKSPACE"
WORKSPACE="$(cd "$WORKSPACE" && pwd -P)"

# proposals-path is a workspace-relative path and must stay inside the workspace.
case "$PROPOSALS_INPUT" in
  /*|..|../*|*/..|*/../*) fail "proposals-path must be a workspace-relative path without '..'" ;;
esac
case "$PROPOSALS_INPUT" in
  *$'\n'*|*$'\r'*) fail "proposals-path must not contain newlines" ;;
esac
PROPOSALS_SRC="$WORKSPACE/$PROPOSALS_INPUT"
[ -f "$PROPOSALS_SRC" ] || fail "proposals file not found in workspace: $PROPOSALS_INPUT"

# Optional subject checkout path (workspace-relative, default workspace root).
SUBJECT_INPUT="${INPUT_SUBJECT_PATH:-.}"
case "$SUBJECT_INPUT" in
  ''|/*|..|../*|*/..|*/../*) fail "subject-path must be a non-empty workspace-relative path without '..'" ;;
esac
case "$SUBJECT_INPUT" in
  *$'\n'*|*$'\r'*) fail "subject-path must not contain newlines" ;;
esac
SUBJECT_DIR="$WORKSPACE/$SUBJECT_INPUT"
[ -d "$SUBJECT_DIR" ] || fail "subject-path directory not found: $SUBJECT_INPUT"
SUBJECT_DIR="$(cd "$SUBJECT_DIR" && pwd -P)"
case "$SUBJECT_DIR/" in
  "$WORKSPACE"/*) ;;
  *) fail "subject-path resolves outside the workspace: $SUBJECT_INPUT" ;;
esac

# Subject identity is the checked-out commit. For pull_request events the default
# checkout is the PR merge commit, not the PR head SHA (github.event.pull_request.head.sha).
SUBJECT_REPOSITORY="${INPUT_SUBJECT_REPOSITORY:-${GITHUB_REPOSITORY:-}}"
[ -n "$SUBJECT_REPOSITORY" ] || fail "subject repository is not set"
[[ "$SUBJECT_REPOSITORY" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
  || fail "subject repository is not an owner/repo slug: '$SUBJECT_REPOSITORY'"
SUBJECT_COMMIT="$(git -C "$SUBJECT_DIR" rev-parse --verify HEAD 2>/dev/null || true)"
if [[ "$SUBJECT_COMMIT" =~ ^[0-9a-f]{64}$ ]]; then
  fail "subject repository uses SHA-256 git object format (64-hex HEAD); Axiom propositions schema v2 requires a 40-hex SHA-1 commit"
fi
[[ "$SUBJECT_COMMIT" =~ ^[0-9a-f]{40}$ ]] \
  || fail "subject checkout is not a git repository with a 40-hex HEAD commit"

RUNNER_TEMP_DIR="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
WORK_ROOT="$RUNNER_TEMP_DIR/axiom-integration"
DIAG_DIR="$RUNNER_TEMP_DIR/axiom-diagnostic"
ASSETS_DIR="$WORK_ROOT/assets"
EXTRACT_DIR="$WORK_ROOT/extract"
STATE_DIR="$WORK_ROOT/state"

rm -rf "$WORK_ROOT" "$DIAG_DIR"
mkdir -p "$ASSETS_DIR" "$EXTRACT_DIR" "$STATE_DIR/data" "$STATE_DIR/logs" "$DIAG_DIR"

# --- 1. Download deterministic release assets ---------------------------------
RELEASE_BASE="https://github.com/Archright/Axiom/releases/download/$TAG"
TARBALL_NAME="axiom-bundle-$TAG-linux-x86_64.tar.gz"
TOP_DIR="axiom-$TAG-linux-x86_64"

fetch_asset() {
  local name="$1"
  curl -fsSL --retry 3 --retry-delay 2 -o "$ASSETS_DIR/$name" "$RELEASE_BASE/$name" \
    || fail "failed to download release asset $TAG/$name"
}

fetch_asset "$TARBALL_NAME"
fetch_asset "manifest.json"
fetch_asset "SHA256SUMS"
fetch_asset "attestation-bundle.jsonl"

# --- 2. Verify the trust chain -----------------------------------------------
# Trust root: the tarball's GitHub artifact attestation. manifest.json and
# SHA256SUMS are unsigned metadata and are only accepted after cross-binding to
# the attested tarball and its extracted binary.
gh attestation verify "$ASSETS_DIR/$TARBALL_NAME" \
  --bundle "$ASSETS_DIR/attestation-bundle.jsonl" \
  --repo Archright/Axiom \
  --signer-workflow Archright/Axiom/.github/workflows/release-ship.yml \
  --source-ref refs/heads/main \
  --predicate-type https://slsa.dev/provenance/v1 \
  --deny-self-hosted-runners \
  --format json > "$WORK_ROOT/attestation-verified.json" \
  || fail "gh attestation verify failed for $TARBALL_NAME"
cp "$WORK_ROOT/attestation-verified.json" "$DIAG_DIR/attestation-verified.json"

TARBALL_SHA="$(sha256sum "$ASSETS_DIR/$TARBALL_NAME" | awk '{print $1}')"
MANIFEST_SHA="$(sha256sum "$ASSETS_DIR/manifest.json" | awk '{print $1}')"

CERT_SOURCE_SHA="$(jq -er '.[0].verificationResult.signature.certificate.sourceRepositoryDigest' "$WORK_ROOT/attestation-verified.json" 2>/dev/null || true)"
[[ "$CERT_SOURCE_SHA" =~ ^[0-9a-f]{40}$ ]] \
  || fail "verified attestation lacks a 40-hex sourceRepositoryDigest"

MANIFEST_TAG="$(jq -er '.tag' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_SCHEMA="$(jq -er '.schemaVersion' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_PLATFORM="$(jq -er '.platform' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_BUNDLE_PATH="$(jq -er '.bundlePath' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_BUNDLE_SHA="$(jq -er '.bundleSha256' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_SOURCE_SHA="$(jq -er '.sourceCommit' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_BIN_SHA="$(jq -er '.binarySha256' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"

[ "$MANIFEST_SCHEMA" = "axiom.release-bundle.manifest.v1" ] || fail "unexpected manifest schemaVersion '$MANIFEST_SCHEMA'"
[ "$MANIFEST_TAG" = "$TAG" ] || fail "manifest tag '$MANIFEST_TAG' != requested tag '$TAG'"
[ "$MANIFEST_PLATFORM" = "linux-x86_64" ] || fail "manifest platform '$MANIFEST_PLATFORM' != linux-x86_64"
[ "$MANIFEST_BUNDLE_PATH" = "$TARBALL_NAME" ] || fail "manifest bundlePath '$MANIFEST_BUNDLE_PATH' != '$TARBALL_NAME'"
[ "$MANIFEST_BUNDLE_SHA" = "$TARBALL_SHA" ] || fail "manifest bundleSha256 does not match tarball sha256"
[ "$MANIFEST_SOURCE_SHA" = "$CERT_SOURCE_SHA" ] || fail "manifest sourceCommit does not match attested certificate source digest"
[[ "$MANIFEST_BIN_SHA" =~ ^[0-9a-f]{64}$ ]] || fail "manifest binarySha256 is not a 64-hex sha256"

# SHA256SUMS is a secondary integrity check (not a trust root).
( cd "$ASSETS_DIR" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ) \
  || fail "SHA256SUMS check failed for downloaded assets"

# Reject unsafe tar entries before extraction.
TAR_LIST="$WORK_ROOT/tar-entries.txt"
tar -tzf "$ASSETS_DIR/$TARBALL_NAME" > "$TAR_LIST" \
  || fail "failed to list tarball entries"
while IFS= read -r entry; do
  [ -n "$entry" ] || fail "tarball contains an empty entry name"
  case "$entry" in
    /*|*\\*) fail "tarball contains an unsafe entry: $entry" ;;
    "$TOP_DIR"|"$TOP_DIR/"*) ;;
    *) fail "tarball entry outside expected top-level directory '$TOP_DIR': $entry" ;;
  esac
  case "/$entry/" in
    *"/../"*) fail "tarball contains path traversal entry: $entry" ;;
  esac
done < "$TAR_LIST"

tar -xzf "$ASSETS_DIR/$TARBALL_NAME" -C "$EXTRACT_DIR" --no-same-owner \
  || fail "failed to extract $TARBALL_NAME"

BUNDLE_ROOT="$EXTRACT_DIR/$TOP_DIR"
[ -d "$BUNDLE_ROOT" ] || fail "bundle top-level directory missing: $TOP_DIR"
AX_BIN="$BUNDLE_ROOT/ax"
[ -f "$AX_BIN" ] || fail "bundle is missing ax"
[ -f "$BUNDLE_ROOT/.axiom_root" ] || fail "bundle is missing .axiom_root"
[ -f "$BUNDLE_ROOT/data/verification_scope.lock" ] || fail "bundle is missing data/verification_scope.lock"
[ -f "$BUNDLE_ROOT/data/baseline.json" ] || fail "bundle is missing data/baseline.json"
chmod +x "$AX_BIN"

AX_SHA="$(sha256sum "$AX_BIN" | awk '{print $1}')"
[ "$AX_SHA" = "$MANIFEST_BIN_SHA" ] || fail "extracted ax sha256 does not match manifest binarySha256"

( cd "$BUNDLE_ROOT" && "$AX_BIN" version ) > "$DIAG_DIR/ax-version.txt" 2>&1 || {
  cat "$DIAG_DIR/ax-version.txt" >&2
  fail "ax version failed after extraction (runtime prerequisites include libpcre3; see ax-version.txt)"
}

# --- 3. Run ax against the workspace as an external subject ------------------
cp "$BUNDLE_ROOT/data/verification_scope.lock" "$STATE_DIR/data/"
cp "$BUNDLE_ROOT/data/baseline.json" "$STATE_DIR/data/"

# Proposals and state live outside the subject tree (zero-footprint contract).
PROPOSALS_COPY="$DIAG_DIR/proposals.json"
cp "$PROPOSALS_SRC" "$PROPOSALS_COPY"
PROPOSALS_SHA="$(sha256sum "$PROPOSALS_COPY" | awk '{print $1}')"
printf '%s  proposals.json\n' "$PROPOSALS_SHA" > "$DIAG_DIR/proposals.sha256"

set +e
(
  cd "$BUNDLE_ROOT"
  AXIOM_STATE_DIR="$STATE_DIR" \
  AXIOM_SUBJECT_REPOSITORY="$SUBJECT_REPOSITORY" \
  AXIOM_SUBJECT_COMMIT="$SUBJECT_COMMIT" \
  "$AX_BIN" prove --proposals "$PROPOSALS_COPY" --project "$SUBJECT_DIR"
) > "$DIAG_DIR/ax_prove.log" 2>&1
AX_EXIT=$?
set -e

STATE_SRC="$STATE_DIR/logs/ax_proof_state.json"
STATE_PRESENT="false"
STATE_PATH=""
if [ -f "$STATE_SRC" ]; then
  STATE_PRESENT="true"
  cp "$STATE_SRC" "$DIAG_DIR/ax_proof_state.json"
  STATE_PATH="$DIAG_DIR/ax_proof_state.json"
fi

# In-contract verification completions (exit 0/1) must persist a proof state.
# A missing state there is a broken run, never a verdict.
ACCOUNTING_BROKEN="false"
if is_accounting_broken "$AX_EXIT" "$STATE_PRESENT"; then
  ACCOUNTING_BROKEN="true"
fi

# Mechanical projection of Axiom's documented 5-state CLI exit contract.
# This is NOT an independent verdict: exit 1 collapses FAIL/BLOCKED/INCONCLUSIVE.
VERDICT="$(project_exit_code "$AX_EXIT")"
if [ "$ACCOUNTING_BROKEN" = "true" ]; then
  # An exit 0/1 without proof state is a broken run; never surface PASS/VERIFICATION_FAILURE.
  VERDICT="UNKNOWN"
fi

# --- 4. Diagnostic artifact + outputs ----------------------------------------
jq -n \
  --arg axiom_release_tag "$TAG" \
  --arg tarball "$TARBALL_NAME" \
  --arg tarball_sha256 "$TARBALL_SHA" \
  --arg manifest_sha256 "$MANIFEST_SHA" \
  --arg ax_sha256 "$AX_SHA" \
  --arg source_commit "$MANIFEST_SOURCE_SHA" \
  --arg subject_repository "$SUBJECT_REPOSITORY" \
  --arg subject_commit "$SUBJECT_COMMIT" \
  --arg proposals_path "$PROPOSALS_INPUT" \
  --arg proposals_sha256 "$PROPOSALS_SHA" \
  --arg exit_code "$AX_EXIT" \
  --arg verdict "$VERDICT" \
  --argjson state_persisted "$STATE_PRESENT" \
  '{
    schemaVersion: "axiom.github.diagnostic.v1",
    axiomRelease: {
      tag: $axiom_release_tag,
      tarball: $tarball,
      tarballSha256: $tarball_sha256,
      manifestSha256: $manifest_sha256,
      axSha256: $ax_sha256,
      sourceCommit: $source_commit
    },
    subject: {
      repository: $subject_repository,
      commit: $subject_commit
    },
    proposals: {
      path: $proposals_path,
      sha256: $proposals_sha256
    },
    result: {
      exitCode: ($exit_code | tonumber),
      verdict: $verdict
    },
    statePersisted: $state_persisted
  }' > "$DIAG_DIR/diagnostic.json" \
  || fail "failed to write diagnostic.json"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## Axiom verification"
    echo ""
    echo "| field | value |"
    echo "|---|---|"
    echo "| axiom release | \`$TAG\` |"
    echo "| subject | \`$SUBJECT_REPOSITORY@$SUBJECT_COMMIT\` |"
    echo "| proposals sha256 | \`$PROPOSALS_SHA\` |"
    echo "| ax prove exit code | \`$AX_EXIT\` |"
    echo "| verdict (exit projection) | \`$VERDICT\` |"
    echo "| proof state persisted | \`$STATE_PRESENT\` |"
    echo ""
    echo "The verdict above is a projection of Axiom's documented CLI exit state, not an independent judgement by this Action."
  } >> "$GITHUB_STEP_SUMMARY"
fi

finalize_outputs "$AX_EXIT" "$VERDICT" "$STATE_PATH"

if [ "$ACCOUNTING_BROKEN" = "true" ]; then
  echo "::error::ax prove exited $AX_EXIT without persisting proof state at $STATE_SRC"
  exit 1
fi

exit "$AX_EXIT"
