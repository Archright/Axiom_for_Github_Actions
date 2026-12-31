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
# shellcheck source=lib/ci_authority.sh
. "$SCRIPT_DIR/lib/ci_authority.sh"
# shellcheck source=lib/ci_contract.sh
. "$SCRIPT_DIR/lib/ci_contract.sh"
# shellcheck source=lib/ci_diagnostics.sh
. "$SCRIPT_DIR/lib/ci_diagnostics.sh"
# shellcheck source=lib/ci_capsule.sh
. "$SCRIPT_DIR/lib/ci_capsule.sh"
# shellcheck source=lib/ci_bundle.sh
. "$SCRIPT_DIR/lib/ci_bundle.sh"
# shellcheck source=lib/ci_runtime.sh
. "$SCRIPT_DIR/lib/ci_runtime.sh"
# shellcheck source=lib/ci_replay.sh
. "$SCRIPT_DIR/lib/ci_replay.sh"
# shellcheck source=lib/ci_replay_closure.sh
. "$SCRIPT_DIR/lib/ci_replay_closure.sh"

DIAG_DIR=""
WORK_ROOT=""
CI_RESULT_PATH=""
REPLAY_REQUIRED="false"
REPLAY_SPEC_IDS=""
REPLAY_LANE=""
RUNTIME_LANES=""
CAPSULE_STATUS="not-attempted"
CAPSULE_PATH=""
CAPSULE_VERDICT=""
CAPSULE_CAPSULE_INTEGRITY=""
CAPSULE_CLAIM_STATUS=""
CAPSULE_ASSESSMENT_COMPLETENESS=""
CAPSULE_CLAIM_ASSESSMENTS=""
CAPSULE_PROVENANCE_STATUS=""
BUNDLE_STATUS="not-attempted"
BUNDLE_PATH=""
BUNDLE_VERIFY_EXIT=""
BUNDLE_EVIDENCE_DIGEST=""
BUNDLE_PROVENANCE_DIGEST=""
BUNDLE_BUNDLE_DIGEST=""
BUNDLE_CERT_COUNT=""
BUNDLE_REQUIRED_LEGS=""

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
  write_output ci-result-path ""
  write_output diagnostics-annotation-count ""
  write_output diagnostics-omitted-count ""
  write_output capsule-status ""
  write_output capsule-path ""
  write_output capsule-verdict ""
  write_output capsule-integrity ""
  write_output capsule-claim-status ""
  write_output capsule-assessment-completeness ""
  write_output capsule-claim-assessments ""
  write_output capsule-provenance-status ""
  write_output bundle-status ""
  write_output bundle-path ""
  write_output bundle-verify-exit ""
  write_output bundle-evidence-digest ""
  write_output bundle-provenance-digest ""
  write_output bundle-digest ""
  write_output bundle-cert-count ""
  write_output bundle-required-legs ""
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
  write_output ci-result-path "$4"
  write_output diagnostics-annotation-count "$5"
  write_output diagnostics-omitted-count "$6"
  write_output capsule-status "$7"
  write_output capsule-path "$8"
  write_output capsule-verdict "$9"
  write_output capsule-integrity "${10}"
  write_output capsule-claim-status "${11}"
  write_output capsule-assessment-completeness "${12}"
  write_output capsule-claim-assessments "${13}"
  write_output capsule-provenance-status "${14}"
  write_output bundle-status "${15}"
  write_output bundle-path "${16}"
  write_output bundle-verify-exit "${17}"
  write_output bundle-evidence-digest "${18}"
  write_output bundle-provenance-digest "${19}"
  write_output bundle-digest "${20}"
  write_output bundle-cert-count "${21}"
  write_output bundle-required-legs "${22}"
}

TAG="${INPUT_AXIOM_RELEASE_TAG:-}"
PROPOSALS_INPUT="${INPUT_PROPOSALS_PATH:-}"
ARTIFACT_NAME="${INPUT_ARTIFACT_NAME:-axiom-diagnostic}"
# P4 A2 opt-in (default off): the capsule follow-up runs only when the caller
# sets the `capsule-followup` input to `true` (or `1`). Any other value leaves
# it unattempted; no capsule command is invoked.
CAPSULE_FOLLOWUP_INPUT="${INPUT_CAPSULE_FOLLOWUP:-false}"
# P4 B3 opt-in (default off): the Evidence Bundle follow-up runs only when the
# caller sets the `bundle-followup` input to `true` (or `1`).
BUNDLE_FOLLOWUP_INPUT="${INPUT_BUNDLE_FOLLOWUP:-false}"

[ -n "$TAG" ] || fail "input axiom-release-tag is required"
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] \
  || fail "invalid axiom-release-tag '$TAG' (expected vX.Y.Z)"
AXIOM_VERSION="${TAG#v}"
SUBJECT_BINDING="static"
CI_RESULT_PATH=""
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

# Runtime lane selection (Core owns lane semantics; the adapter only passes
# `--lane <lane>` to Core preflight and provisions the CONDITIONAL components
# the contract declares for that lane). Explicit input wins; otherwise a Cargo
# subject (Cargo.toml at the subject root) selects Core's rust-lane, matching
# Core's own --project dispatch.
RUNTIME_LANE="${INPUT_RUNTIME_LANE:-}"
case "$RUNTIME_LANE" in
  ''|rust-lane) ;;
  *) fail "input runtime-lane '$RUNTIME_LANE' is not supported (allowed: empty or rust-lane)" ;;
esac
if [ -z "$RUNTIME_LANE" ] && [ -f "$SUBJECT_DIR/Cargo.toml" ]; then
  RUNTIME_LANE="rust-lane"
fi
RUNTIME_LANES="$RUNTIME_LANE"

# Optional customer scope lock (workspace-relative). When set, it is seeded
# into the state root at data/verification_scope.lock instead of the bundle's
# topic-neutral lock. The file is copied verbatim; Core remains the validator.
SCOPE_LOCK_INPUT="${INPUT_SCOPE_LOCK_PATH:-}"
SCOPE_LOCK_SOURCE="bundle"
SCOPE_LOCK_SRC=""
if [ -n "$SCOPE_LOCK_INPUT" ]; then
  case "$SCOPE_LOCK_INPUT" in
    /*|..|../*|*/..|*/../*) fail "scope-lock-path must be a workspace-relative path without '..'" ;;
  esac
  case "$SCOPE_LOCK_INPUT" in
    *$'\n'*|*$'\r'*) fail "scope-lock-path must not contain newlines" ;;
  esac
  SCOPE_LOCK_SRC="$WORKSPACE/$SCOPE_LOCK_INPUT"
  [ -f "$SCOPE_LOCK_SRC" ] || fail "scope lock file not found in workspace: $SCOPE_LOCK_INPUT"
  SCOPE_LOCK_SOURCE="workspace"
fi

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

# Verification authority (issue #29): the rust-lane run verifies the
# `rust_targets` declared by the scope lock; the propositions document is
# subject-bound but advisory (claim-form propositions are capability-only
# intake facts in Core and cannot drive a verdict). Every other lane is
# proposition-driven. Recorded explicitly in diagnostic.json and the job
# summary so a passing verdict cannot be attributed to an unattempted
# proposition.
VERDICT_AUTHORITY="$(verdict_authority_for_lane "$RUNTIME_LANE")"
PROPOSALS_ROLE="$(proposals_role_for_authority "$VERDICT_AUTHORITY")"
if [ "$VERDICT_AUTHORITY" = "scope-lock" ] && [ "$SCOPE_LOCK_SOURCE" != "workspace" ]; then
  # rust-lane with the bundle's topic-neutral lock: no subject-declared
  # target manifest exists, so the lane has no declared authority to run on.
  VERDICT_AUTHORITY="undeclared"
  PROPOSALS_ROLE="advisory"
fi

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

MANIFEST_SCHEMA="$(jq -er '.schemaVersion' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_TAG="$(jq -er '.tag' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_VERSION="$(jq -er '.version' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_PLATFORM="$(jq -er '.platform' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_BUNDLE_PATH="$(jq -er '.bundlePath' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_BUNDLE_SHA="$(jq -er '.bundleSha256' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_SOURCE_SHA="$(jq -er '.sourceCommit' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_BIN_SHA="$(jq -er '.binarySha256' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_RUNTIME_CONTRACT_SHA="$(jq -r '.runtimeContractSha256 // ""' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_EVIDENCE_VERIFIER_SHA="$(jq -r '.evidenceVerifierSha256 // ""' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"
MANIFEST_VERIFIER_BUILD_ID="$(jq -r '.verifierBuildId // ""' "$ASSETS_DIR/manifest.json" 2>/dev/null || true)"

[ "$MANIFEST_SCHEMA" = "axiom.release-bundle.manifest.v1" ] || fail "unexpected manifest schemaVersion '$MANIFEST_SCHEMA'"
[ "$MANIFEST_TAG" = "$TAG" ] || fail "manifest tag '$MANIFEST_TAG' != requested tag '$TAG'"
[ "$MANIFEST_VERSION" = "${TAG#v}" ] || fail "manifest version '$MANIFEST_VERSION' != requested tag version '${TAG#v}'"
[ "$MANIFEST_PLATFORM" = "linux-x86_64" ] || fail "manifest platform '$MANIFEST_PLATFORM' != linux-x86_64"
[ "$MANIFEST_BUNDLE_PATH" = "$TARBALL_NAME" ] || fail "manifest bundlePath '$MANIFEST_BUNDLE_PATH' != '$TARBALL_NAME'"
[ "$MANIFEST_BUNDLE_SHA" = "$TARBALL_SHA" ] || fail "manifest bundleSha256 does not match tarball sha256"
[ "$MANIFEST_SOURCE_SHA" = "$CERT_SOURCE_SHA" ] || fail "manifest sourceCommit does not match attested certificate source digest"
[[ "$MANIFEST_BIN_SHA" =~ ^[0-9a-f]{64}$ ]] || fail "manifest binarySha256 is not a 64-hex sha256"
if [ -n "$MANIFEST_RUNTIME_CONTRACT_SHA" ]; then
  [[ "$MANIFEST_RUNTIME_CONTRACT_SHA" =~ ^[0-9a-f]{64}$ ]] \
    || fail "manifest runtimeContractSha256 is not a 64-hex sha256"
fi
# v0.9.0 section 1b amendment: the bundle ships the standalone evidence
# verifier at the archive root, digest-bound by manifest.evidenceVerifierSha256
# (optional verifierBuildId). A manifest that declares the field must match the
# extracted binary; a release without the field has no verifier surface.
if [ -n "$MANIFEST_EVIDENCE_VERIFIER_SHA" ]; then
  [[ "$MANIFEST_EVIDENCE_VERIFIER_SHA" =~ ^[0-9a-f]{64}$ ]] \
    || fail "manifest evidenceVerifierSha256 is not a 64-hex sha256"
fi
if [ -n "$MANIFEST_VERIFIER_BUILD_ID" ]; then
  [[ "$MANIFEST_VERIFIER_BUILD_ID" =~ ^[0-9a-f]{64}$ ]] \
    || fail "manifest verifierBuildId is not a 64-hex sha256"
fi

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
if [ -n "$MANIFEST_EVIDENCE_VERIFIER_SHA" ]; then
  [ -f "$BUNDLE_ROOT/evidence-verify" ] \
    || fail "manifest evidenceVerifierSha256 is set but evidence-verify is missing from the bundle"
  chmod +x "$BUNDLE_ROOT/evidence-verify"
  bundle_verifier_check "$BUNDLE_ROOT" "$MANIFEST_EVIDENCE_VERIFIER_SHA" \
    || fail "extracted evidence-verify sha256 does not match manifest evidenceVerifierSha256"
fi

CONTRACT_MODE="legacy"
RUNTIME_BOOTSTRAP_SUMMARY="$DIAG_DIR/runtime-bootstrap.json"
REPLAY_PREREQ_SUMMARY="$DIAG_DIR/replay-prerequisites.json"
if [ -n "$MANIFEST_RUNTIME_CONTRACT_SHA" ]; then
  CONTRACT_PATH="$BUNDLE_ROOT/config/runtime/axiom.runtime-contract.json"
  [ -f "$CONTRACT_PATH" ] \
    || fail "manifest runtimeContractSha256 is set but config/runtime/axiom.runtime-contract.json is missing from the bundle"
  CONTRACT_SHA="$(sha256sum "$CONTRACT_PATH" | awk '{print $1}')"
  [ "$CONTRACT_SHA" = "$MANIFEST_RUNTIME_CONTRACT_SHA" ] \
    || fail "extracted runtime contract sha256 does not match manifest runtimeContractSha256"
  cp "$CONTRACT_PATH" "$DIAG_DIR/axiom.runtime-contract.json"

  # Replay prerequisite detection: a lane-form proposition whose committed
  # bundle spec stamps a replay harness (config/spec/**/*.json with a `replay`
  # object) executes the Nim counterexample-replay harness. Resolve the
  # proposal specIds against the verified bundle catalog (no hardcoded spec
  # ids) and select the contract lane that provisions/checks `nim`; the
  # subject dependency roots are checked fail-closed after preflight.
  REPLAY_SPEC_IDS="$(replay_required_spec_ids "$PROPOSALS_SRC" "$BUNDLE_ROOT")"
  if [ -n "$REPLAY_SPEC_IDS" ]; then
    REPLAY_REQUIRED="true"
    REPLAY_LANE="$(runtime_contract_lane_for_component "$CONTRACT_PATH" nim || true)"
    if [ -z "$REPLAY_LANE" ]; then
      fail "replay prerequisite missing: runtime contract declares no selectable lane for replay toolchain component 'nim' (replay-stamping spec(s): $(printf '%s' "$REPLAY_SPEC_IDS" | tr '\n' ' '))"
    fi
    case ",$RUNTIME_LANES," in
      *",$REPLAY_LANE,"*) ;;
      *) RUNTIME_LANES="${RUNTIME_LANES:+$RUNTIME_LANES,}$REPLAY_LANE" ;;
    esac
  fi

  # Manifest-driven runtime bootstrap (Core runtime contract consumption):
  # only after the contract bytes are bound to the attested manifest do we
  # read REQUIRED components, officialSource, and pinned sha256 assets. All
  # provisioning is fail-closed; Core's own `ax version --preflight --json`
  # remains the final READY authority below.
  if ! runtime_bootstrap "$WORK_ROOT/runtime" "$CONTRACT_PATH" \
       "linux-x86_64" "$DIAG_DIR" "$RUNTIME_LANES"; then
    # Do not fail the adapter here: the contract is a capability declaration,
    # Core preflight is the authority that decides READY/NOT_READY. Record
    # the bootstrap summary and let preflight run so its JSON carries the
    # exact blockers (verdict=UNKNOWN on fail, never a fabricated verdict).
    echo "::warning::Core runtime bootstrap could not provision every selected component (see runtime-bootstrap.json)" >&2
  fi
  if [ -f "$WORK_ROOT/runtime/runtime-env.sh" ]; then
    # shellcheck disable=SC1091
    . "$WORK_ROOT/runtime/runtime-env.sh"
  fi
  CONTRACT_MODE="ci-result"
  SUBJECT_BINDING="execution-bound"
else
  jq -n '{
    schemaVersion: "axiom.github.runtime-bootstrap.v1",
    status: "not-applicable",
    detail: "release manifest carries no runtimeContractSha256 (legacy mode)",
    contractSha256: "",
    lane: null,
    provisionedCount: 0,
    componentCount: 0,
    runtimeDir: "",
    components: []
  }' > "$RUNTIME_BOOTSTRAP_SUMMARY"
fi

( cd "$BUNDLE_ROOT" && "$AX_BIN" version ) > "$DIAG_DIR/ax-version.txt" 2>&1 || {
  cat "$DIAG_DIR/ax-version.txt" >&2
  fail "ax version failed after extraction (runtime prerequisites include libpcre3; see ax-version.txt)"
}

# --- 2b. Verify Core's runtime contract preflight (P3) ------------------------
if [ "$CONTRACT_MODE" = "ci-result" ]; then
  PREFLIGHT_ARGS=(version --preflight --json)
  PREFLIGHT_LANES=()
  if [ -n "$RUNTIME_LANES" ]; then
    IFS=',' read -r -a PREFLIGHT_LANES <<< "$RUNTIME_LANES"
    for lane in "${PREFLIGHT_LANES[@]}"; do
      PREFLIGHT_ARGS+=(--lane "$lane")
    done
  fi
  set +e
  (
    cd "$BUNDLE_ROOT"
    AXIOM_ROOT="$BUNDLE_ROOT" "$AX_BIN" "${PREFLIGHT_ARGS[@]}"
  ) > "$DIAG_DIR/runtime-preflight.json" 2> "$DIAG_DIR/runtime-preflight.err"
  PREFLIGHT_EXIT=$?
  set -e
  if [ "$PREFLIGHT_EXIT" -ne 0 ] || ! runtime_preflight_validate "$DIAG_DIR/runtime-preflight.json" "$AXIOM_VERSION" "linux-x86_64" "$RUNTIME_LANES"; then
    if [ -s "$DIAG_DIR/runtime-preflight.err" ]; then
      sed -n '1,20p' "$DIAG_DIR/runtime-preflight.err" >&2
    fi
    PREFLIGHT_BLOCKERS=""
    if [ -f "$DIAG_DIR/runtime-preflight.json" ]; then
      PREFLIGHT_BLOCKERS="$(jq -r '[.blockers[]? | ((.component // "?") + ": " + (.reason // ""))] | join("; ")' "$DIAG_DIR/runtime-preflight.json" 2>/dev/null || true)"
    fi
    fail "ax version --preflight did not report READY for linux-x86_64${RUNTIME_LANES:+ lanes $RUNTIME_LANES} on $TAG (exit $PREFLIGHT_EXIT; see runtime-preflight.json${PREFLIGHT_BLOCKERS:+; blockers: $PREFLIGHT_BLOCKERS})"
  fi
fi

# --- 2c. Replay prerequisites (fail closed before prove) ---------------------
# When a replay-stamping lane is selected, the subject's replay dependency
# roots must be available before prove. Resolution order, mirroring Core's
# override-wins-wholesale rule:
#   1. explicit AXIOM_REPLAY_DEP_PATHS override (':' -separated existing dirs);
#   2. closure derived from the subject's own lock (nix/libp2p.lock, else
#      nimble.lock, else Cargo.lock), each Nim package staged at its locked
#      40-hex revision and the staged HEADs re-verified against the lock;
#   3. populated Nimble store under $HOME/.nimble.
# Missing/invalid roots fail closed here with a named prerequisite instead of
# letting the replay degrade silently to propositionVerdict=UNKNOWN.
REPLAY_DEP_JSON="$(jq -n --arg env "AXIOM_REPLAY_DEP_PATHS" '{
  envVar: $env,
  source: "not-required",
  status: "not-required",
  detail: "no replay-stamping lane selected by the proposals document",
  entries: []
}')"
REPLAY_DEP_OK="true"
REPLAY_CLOSURE_SUMMARY="$DIAG_DIR/replay-dependency-closure.json"
REPLAY_DERIVED_PATHS=""
REPLAY_CLOSURE_SOURCE="none"
if [ "$REPLAY_REQUIRED" = "true" ]; then
  # Resolution order (override wins wholesale, mirroring Core):
  #   1. explicit AXIOM_REPLAY_DEP_PATHS override (never stage the lock);
  #   2. closure derived from the subject's own lock and staged at pinned
  #      40-hex revisions, with the staged HEADs re-verified against the lock;
  #   3. populated Nimble store under $HOME/.nimble;
  #   4. fail closed with the named AXIOM_REPLAY_DEP_PATHS diagnostic.
  # A subject that declares a lock whose entries are malformed or cannot be
  # checked out at the pinned revision fails closed immediately (never falls
  # back to a store or to "latest").
  REPLAY_OVERRIDE_NORMALIZED="$(replay_dep_paths_normalized "${AXIOM_REPLAY_DEP_PATHS:-}")"
  if [ -n "$REPLAY_OVERRIDE_NORMALIZED" ]; then
    REPLAY_CLOSURE_SOURCE="override"
  else
    if REPLAY_DERIVED_PATHS="$(replay_closure_stage "$SUBJECT_DIR" "$WORK_ROOT/replay-deps" "$REPLAY_CLOSURE_SUMMARY")"; then
      if ! replay_closure_verify_staged "$REPLAY_CLOSURE_SUMMARY" "$REPLAY_DERIVED_PATHS" 2>"$DIAG_DIR/replay-closure-verify.err"; then
        REPLAY_CLOSURE_VERIFY_ERR="$(tr '\n' ' ' < "$DIAG_DIR/replay-closure-verify.err" | sed 's/[[:space:]]*$//')"
        rm -f "$DIAG_DIR/replay-closure-verify.err"
        REPLAY_CLOSURE_SOURCE="subject-lock"
        jq -n \
          --arg required "$REPLAY_REQUIRED" \
          --arg detail "$REPLAY_CLOSURE_VERIFY_ERR" \
          --arg specs "$REPLAY_SPEC_IDS" \
          --arg lanes "$RUNTIME_LANES" \
          --slurpfile closure "$REPLAY_CLOSURE_SUMMARY" \
          '{schemaVersion: "axiom.github.replay-prerequisites.v1", required: ($required == "true"),
            specIds: ($specs | split("\n") | map(select(length > 0))),
            lanes: ($lanes | split(",") | map(select(length > 0))),
            toolchain: null,
            dependencyRoots: {envVar: "AXIOM_REPLAY_DEP_PATHS", source: "subject-lock", status: "invalid",
              detail: ("staged dependency closure does not match the subject lock: " + $detail), entries: [],
              derivedFrom: ($closure[0].derivedFrom // null)}}' \
          > "$REPLAY_PREREQ_SUMMARY" || true
        fail "replay prerequisite mismatch: staged dependency closure does not match the subject lock ($REPLAY_CLOSURE_VERIFY_ERR)"
      fi
      rm -f "$DIAG_DIR/replay-closure-verify.err"
      REPLAY_CLOSURE_SOURCE="subject-lock"
    else
      REPLAY_CLOSURE_SOURCE="$(jq -r '.source // "none"' "$REPLAY_CLOSURE_SUMMARY" 2>/dev/null || echo "none")"
      REPLAY_CLOSURE_STATUS="$(jq -r '.status // ""' "$REPLAY_CLOSURE_SUMMARY" 2>/dev/null || true)"
      REPLAY_CLOSURE_DETAIL="$(jq -r '.detail // ""' "$REPLAY_CLOSURE_SUMMARY" 2>/dev/null || true)"
      if [ "$REPLAY_CLOSURE_STATUS" = "invalid" ] || [ "$REPLAY_CLOSURE_STATUS" = "failed" ]; then
        jq -n \
          --arg source "$REPLAY_CLOSURE_SOURCE" \
          --arg status "$REPLAY_CLOSURE_STATUS" \
          --arg detail "$REPLAY_CLOSURE_DETAIL" \
          --arg specs "$REPLAY_SPEC_IDS" \
          --arg lanes "$RUNTIME_LANES" \
          --slurpfile closure "$REPLAY_CLOSURE_SUMMARY" \
          '{schemaVersion: "axiom.github.replay-prerequisites.v1", required: true,
            specIds: ($specs | split("\n") | map(select(length > 0))),
            lanes: ($lanes | split(",") | map(select(length > 0))),
            toolchain: null,
            dependencyRoots: {envVar: "AXIOM_REPLAY_DEP_PATHS", source: $source, status: $status,
              detail: $detail, entries: [],
              derivedFrom: ($closure[0].derivedFrom // null)}}' \
          > "$REPLAY_PREREQ_SUMMARY" || true
        fail "replay prerequisite $REPLAY_CLOSURE_STATUS: subject dependency closure could not be staged from the subject lock ($REPLAY_CLOSURE_DETAIL)"
      fi
    fi
  fi
  if REPLAY_DEP_JSON="$(replay_dependency_roots_assess "${AXIOM_REPLAY_DEP_PATHS:-}" "${HOME:-}" "$REPLAY_CLOSURE_SUMMARY" "$REPLAY_DERIVED_PATHS")"; then
    REPLAY_DEP_OK="true"
  else
    REPLAY_DEP_OK="false"
  fi
  # Hand the resolved roots to Core (prove and the optional capsule-export
  # re-execution) through the documented override env var. The explicit
  # override path is already in the environment; only the subject-lock derived
  # roots need exporting.
  if [ "$REPLAY_DEP_OK" = "true" ] && [ "$REPLAY_CLOSURE_SOURCE" = "subject-lock" ]; then
    AXIOM_REPLAY_DEP_PATHS="$REPLAY_DERIVED_PATHS"
    export AXIOM_REPLAY_DEP_PATHS
  fi
fi
REPLAY_TOOLCHAIN_JSON='{"component":"nim","status":"not-selected","checked":false,"ok":false,"observed":"","expectedVersion":""}'
if [ -f "$DIAG_DIR/runtime-preflight.json" ]; then
  REPLAY_TOOLCHAIN_JSON="$(jq -c '
    [(.components // [])[] | select(.name == "nim") |
      {component: "nim", requirement: .requirement, expectedVersion: .expectedVersion,
       status: .status, checked: .checked, ok: .ok, observed: .observed}] | .[0] //
    {component: "nim", status: "absent", checked: false, ok: false, observed: "", expectedVersion: ""}
  ' "$DIAG_DIR/runtime-preflight.json" 2>/dev/null || printf '%s' "$REPLAY_TOOLCHAIN_JSON")"
fi
REPLAY_LANES_JSON="$(jq -n --arg lanes "$RUNTIME_LANES" '$lanes | split(",") | map(select(length > 0))')"
REPLAY_SPECS_JSON="$(jq -n --arg specs "$REPLAY_SPEC_IDS" '$specs | split("\n") | map(select(length > 0))')"
jq -n \
  --arg required "$REPLAY_REQUIRED" \
  --argjson specs "$REPLAY_SPECS_JSON" \
  --argjson lanes "$REPLAY_LANES_JSON" \
  --argjson toolchain "$REPLAY_TOOLCHAIN_JSON" \
  --argjson dependency_roots "$REPLAY_DEP_JSON" \
  '{
    schemaVersion: "axiom.github.replay-prerequisites.v1",
    required: ($required == "true"),
    specIds: $specs,
    lanes: $lanes,
    toolchain: $toolchain,
    dependencyRoots: $dependency_roots
  }' > "$REPLAY_PREREQ_SUMMARY" \
  || fail "failed to write replay-prerequisites.json"

if [ "$REPLAY_REQUIRED" = "true" ] && [ "$REPLAY_DEP_OK" != "true" ]; then
  REPLAY_DEP_DETAIL="$(jq -r '.detail' <<<"$REPLAY_DEP_JSON")"
  REPLAY_SPECS_DISPLAY="$(printf '%s' "$REPLAY_SPEC_IDS" | tr '\n' ' ' | sed 's/ $//')"
  fail "replay prerequisite missing: subject dependency roots unavailable for replay-stamping spec(s) [$REPLAY_SPECS_DISPLAY] ($REPLAY_DEP_DETAIL); set AXIOM_REPLAY_DEP_PATHS to ':'-separated existing package roots or populate \$HOME/.nimble/pkgs2; see replay-prerequisites.json"
fi

# --- 3. Run ax against the workspace as an external subject ------------------
# Final assertion before prove: the staged closure still matches the subject
# lock's declared revisions (a mismatch fails closed, never builds a different
# closure).
if [ "$REPLAY_REQUIRED" = "true" ] && [ "$REPLAY_DEP_OK" = "true" ] \
  && [ "$REPLAY_CLOSURE_SOURCE" = "subject-lock" ]; then
  if ! REPLAY_CLOSURE_VERIFY_ERR="$(replay_closure_verify_staged "$REPLAY_CLOSURE_SUMMARY" "$REPLAY_DERIVED_PATHS" 2>&1)"; then
    fail "replay prerequisite mismatch before prove: staged dependency closure does not match the subject lock ($REPLAY_CLOSURE_VERIFY_ERR)"
  fi
fi
if [ "$SCOPE_LOCK_SOURCE" = "workspace" ]; then
  cp "$SCOPE_LOCK_SRC" "$STATE_DIR/data/verification_scope.lock"
else
  cp "$BUNDLE_ROOT/data/verification_scope.lock" "$STATE_DIR/data/"
fi
SCOPE_LOCK_SHA="$(sha256sum "$STATE_DIR/data/verification_scope.lock" | awk '{print $1}')"
cp "$BUNDLE_ROOT/data/baseline.json" "$STATE_DIR/data/"

# Proposals and state live outside the subject tree (zero-footprint contract).
PROPOSALS_COPY="$DIAG_DIR/proposals.json"
cp "$PROPOSALS_SRC" "$PROPOSALS_COPY"
PROPOSALS_SHA="$(sha256sum "$PROPOSALS_COPY" | awk '{print $1}')"
printf '%s  proposals.json\n' "$PROPOSALS_SHA" > "$DIAG_DIR/proposals.sha256"

if [ "$CONTRACT_MODE" = "ci-result" ]; then
  # P1: Core measures the --project checkout identity and binds the run to it.
  # The subject commit claims are carried by the propositions document;
  # AXIOM_SUBJECT_COMMIT is intentionally not set here, because it requires
  # exact equality with the declared claim and would reject the contract's
  # allowed ancestor case (declared PR head, checkout at the merge commit).
  set +e
  (
    cd "$BUNDLE_ROOT"
    AXIOM_STATE_DIR="$STATE_DIR" \
    AXIOM_SUBJECT_REPOSITORY="$SUBJECT_REPOSITORY" \
    "$AX_BIN" prove --proposals "$PROPOSALS_COPY" --project "$SUBJECT_DIR" \
      --subject-binding execution-bound --fresh
  ) > "$DIAG_DIR/ax_prove.log" 2>&1
  AX_EXIT=$?
  set -e
else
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
fi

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

# P2: consume Core's canonical external-subject CI result when the release
# carries the contract. Core's runOutcome.verdict is the sole machine verdict.
CI_RESULT_VALID="false"
if [ "$CONTRACT_MODE" = "ci-result" ] \
  && [ "$STATE_PRESENT" = "true" ] \
  && { [ "$AX_EXIT" = "0" ] || [ "$AX_EXIT" = "1" ]; }; then
  set +e
  (
    cd "$BUNDLE_ROOT"
    AXIOM_ROOT="$BUNDLE_ROOT" "$AX_BIN" report --ci-result \
      --state-file "$STATE_SRC" --subject-root "$SUBJECT_DIR"
  ) > "$DIAG_DIR/ci-result.json" 2> "$DIAG_DIR/ci-result.err"
  CI_REPORT_EXIT=$?
  set -e
  if [ "$CI_REPORT_EXIT" -le 1 ] \
    && ci_result_validate "$DIAG_DIR/ci-result.json" "$AXIOM_VERSION" "$AX_SHA" \
         "$SUBJECT_REPOSITORY" "$SUBJECT_COMMIT" "execution-bound" \
         2> "$DIAG_DIR/ci-result-validation.err"; then
    CORE_VERDICT="$(ci_result_verdict "$DIAG_DIR/ci-result.json" || true)"
    CONTRACT_OK="true"
    if [ -z "$CORE_VERDICT" ]; then
      CORE_VERDICT="UNKNOWN"
      CONTRACT_OK="false"
    fi
    if [ "$CI_REPORT_EXIT" != "$AX_EXIT" ]; then
      echo "::error::ax report --ci-result exit $CI_REPORT_EXIT != ax prove exit $AX_EXIT" >&2
      CONTRACT_OK="false"
    fi
    if [ "$AX_EXIT" = "0" ] && [ "$CORE_VERDICT" != "PASS" ]; then
      echo "::error::ax prove exited 0 but canonical runOutcome.verdict is $CORE_VERDICT" >&2
      CONTRACT_OK="false"
    fi
    if [ "$AX_EXIT" = "1" ] && [ "$CORE_VERDICT" = "PASS" ]; then
      echo "::error::ax prove exited 1 but canonical runOutcome.verdict is PASS" >&2
      CONTRACT_OK="false"
    fi
    if [ "$CONTRACT_OK" = "true" ]; then
      CI_RESULT_PATH="$DIAG_DIR/ci-result.json"
      CI_RESULT_VALID="true"
      VERDICT="$CORE_VERDICT"
    else
      rm -f "$DIAG_DIR/ci-result.json"
      CI_RESULT_PATH=""
      ACCOUNTING_BROKEN="true"
      VERDICT="UNKNOWN"
    fi
  else
    rm -f "$DIAG_DIR/ci-result.json"
    CI_RESULT_PATH=""
    VALIDATION_REASON="$(cat "$DIAG_DIR/ci-result-validation.err" 2>/dev/null || true)"
    echo "::error::ax report --ci-result failed (exit $CI_REPORT_EXIT) or returned a non-contract document${VALIDATION_REASON:+: $VALIDATION_REASON}" >&2
    ACCOUNTING_BROKEN="true"
    VERDICT="UNKNOWN"
  fi
fi

# --- 3a. Verification authority record (issue #29) ---------------------------
# Core's runOutcome.verdict is the sole machine verdict, but the AUTHORITY it
# came from is recorded explicitly and bound below: on the Rust lane
# `ax prove --project` verifies the scope lock's `rust_targets`; claim-form
# propositions are capability-only intake facts (Core contract §14) and never
# drive a verdict. The capability entries are projected verbatim from Core's
# validated display rollup (never recomputed). The binding check runs after
# diagnostic.json is written and fails closed without a verdict.
VERDICT_AUTHORITY_SUMMARY="$DIAG_DIR/verdict-authority.json"
verdict_authority_record "$VERDICT_AUTHORITY" "$PROPOSALS_ROLE" \
  "$SCOPE_LOCK_SOURCE" "$SCOPE_LOCK_SHA" "${CI_RESULT_PATH:-}" \
  > "$VERDICT_AUTHORITY_SUMMARY" \
  || fail "failed to write verdict-authority.json"
if [ "$VERDICT_AUTHORITY" = "scope-lock" ] && [ "$VERDICT" = "PASS" ] \
  && [ "$CI_RESULT_VALID" != "true" ]; then
  # A PASS attributed to the scope-lock authority must come from a sealed
  # canonical CI result; a legacy/exit-projected PASS has no bound display.
  fail "scope-lock verdict authority requires a canonical axiom.ci-result.v1 result for PASS (contractMode=$CONTRACT_MODE, axExit=$AX_EXIT)"
fi

# --- 3b. Optional Core diagnostics -> GitHub annotations (P6) ----------------
# Non-authority: annotation commands never change step/job outcome (the runner
# AddIssue path leaves CommandResult untouched); the verdict and exit code stay
# Core's own. A malformed diagnostics block is ignored (never promoted and
# never allowed to alter the verdict), recorded for the diagnostic artifact.
DIAGNOSTICS_SUMMARY="$DIAG_DIR/diagnostics-summary.json"
DIAGNOSTICS_PRESENT="false"
DIAGNOSTICS_VALID="true"
if [ "$CI_RESULT_VALID" = "true" ] && jq -e 'has("diagnostics")' "$CI_RESULT_PATH" >/dev/null 2>&1; then
  DIAGNOSTICS_PRESENT="true"
  if ci_diagnostics_validate "$CI_RESULT_PATH"; then
    ci_diagnostics_emit "$CI_RESULT_PATH" "$DIAGNOSTICS_SUMMARY"
  else
    DIAGNOSTICS_VALID="false"
    ci_diagnostics_invalid_summary "$DIAGNOSTICS_SUMMARY"
    echo "::warning::Axiom diagnostics block ignored: not a valid axiom.ci-diagnostics.v1 document" >&2
  fi
else
  ci_diagnostics_absent_summary "$DIAGNOSTICS_SUMMARY"
fi

# --- 3c. Optional Core evidence capsule (P4 A2, v0.8.0+, opt-in) ------------
# Non-authority: a separate follow-up command pair after an in-contract prove
# run. The export re-executes the recorded replay harness and never touches
# the prove exit or runOutcome; this adapter never changes the verdict or exit
# code from a capsule outcome and never promotes a claim status. Opt-in: the
# `capsule-followup` input defaults to false; only `true` (or `1`) attempts the
# follow-up. Attempted only when opted in, the verified manifest version is
# >= 0.8.0, prove exited 0/1 and a proof state was persisted. Any export
# refusal (e.g. no replay-confirmed disproof) is recorded honestly as
# not-produced.
CAPSULE_SUMMARY="$DIAG_DIR/capsule-summary.json"
if [ "$ACCOUNTING_BROKEN" = "false" ]; then
  capsule_consume "$BUNDLE_ROOT" "$AX_BIN" "$STATE_DIR" "$STATE_SRC" "$DIAG_DIR" \
    "$MANIFEST_VERSION" "$AX_EXIT" "$STATE_PRESENT" "$CAPSULE_FOLLOWUP_INPUT"
else
  # A broken in-contract accounting run never attempts capsule export.
  CAPSULE_STATUS="not-attempted"
  CAPSULE_PATH=""
  CAPSULE_VERDICT=""
  CAPSULE_CAPSULE_INTEGRITY=""
  CAPSULE_CLAIM_STATUS=""
  CAPSULE_ASSESSMENT_COMPLETENESS=""
  CAPSULE_CLAIM_ASSESSMENTS=""
  CAPSULE_PROVENANCE_STATUS=""
  CAPSULE_SUPPORTED_JSON="false"
  if capsule_version_supported "$MANIFEST_VERSION"; then
    CAPSULE_SUPPORTED_JSON="true"
  fi
  CAPSULE_OPTIN_JSON="false"
  case "$CAPSULE_FOLLOWUP_INPUT" in true|1) CAPSULE_OPTIN_JSON="true" ;; esac
  jq -n --argjson supported "$CAPSULE_SUPPORTED_JSON" --argjson opt_in "$CAPSULE_OPTIN_JSON" '{
    optIn: $opt_in,
    supported: $supported,
    attempted: false,
    status: "not-attempted",
    capsulePath: "",
    export: {present: false, valid: false, exitCode: null, verdict: null, detail: null},
    verify: {present: false, valid: false, exitCode: null, verdict: null, detail: null,
             capsuleIntegrity: null, claimStatus: null, assessmentCompleteness: null,
             claimAssessments: null, provenanceAnchorStatus: null}
  }' > "$CAPSULE_SUMMARY"
  CAPSULE_STATUS="$(jq -r '.status' "$CAPSULE_SUMMARY")"
fi

# --- 3d. Optional Core Evidence Bundle v2 (P4 B3, v0.9.0+, opt-in) ----------
# Non-authority: a separate follow-up chain after an in-contract prove run.
# The chain consumes Core's canonical admission export (`ax cert export`) and
# projects it into an Evidence Bundle v2 via the shipped standalone
# `evidence-verify`, then verifies the bundle with `--profile core` (bundle-
# only legs). It never changes the verdict or exit code and never promotes a
# leg status. Opt-in: the `bundle-followup` input defaults to false.
BUNDLE_SUMMARY="$DIAG_DIR/bundle-summary.json"
if [ "$ACCOUNTING_BROKEN" = "false" ]; then
  bundle_consume "$BUNDLE_ROOT" "$AX_BIN" "$STATE_DIR" "$STATE_SRC" "$DIAG_DIR" \
    "$MANIFEST_VERSION" "$AX_EXIT" "$STATE_PRESENT" "$BUNDLE_FOLLOWUP_INPUT" \
    "$SUBJECT_REPOSITORY" "$SUBJECT_COMMIT" "$SUBJECT_DIR" \
    "$MANIFEST_EVIDENCE_VERIFIER_SHA" "$MANIFEST_VERIFIER_BUILD_ID"
else
  BUNDLE_STATUS="not-attempted"
  BUNDLE_PATH=""
  BUNDLE_VERIFY_EXIT=""
  BUNDLE_EVIDENCE_DIGEST=""
  BUNDLE_PROVENANCE_DIGEST=""
  BUNDLE_BUNDLE_DIGEST=""
  BUNDLE_CERT_COUNT=""
  BUNDLE_REQUIRED_LEGS=""
  BUNDLE_SUPPORTED_JSON="false"
  if bundle_version_supported "$MANIFEST_VERSION" \
    && [[ "$MANIFEST_EVIDENCE_VERIFIER_SHA" =~ ^[0-9a-f]{64}$ ]]; then
    BUNDLE_SUPPORTED_JSON="true"
  fi
  BUNDLE_OPTIN_JSON="false"
  case "$BUNDLE_FOLLOWUP_INPUT" in true|1) BUNDLE_OPTIN_JSON="true" ;; esac
  jq -n --argjson supported "$BUNDLE_SUPPORTED_JSON" --argjson opt_in "$BUNDLE_OPTIN_JSON" \
    --arg verifier_sha "$MANIFEST_EVIDENCE_VERIFIER_SHA" \
    --arg verifier_build_id "$MANIFEST_VERIFIER_BUILD_ID" '{
      optIn: $opt_in,
      supported: $supported,
      attempted: false,
      status: "not-attempted",
      bundlePath: "",
      verifier: {sha256: $verifier_sha, buildId: $verifier_build_id},
      canonicalExport: {present: false, valid: false, exitCode: null, verdict: null,
                        certificateSetDigest: null, certificateCount: null},
      canonicalExportVerification: {present: false, valid: false, exitCode: null, verdict: null},
      export: {present: false, valid: false, exitCode: null, detail: null},
      verify: {present: false, valid: false, exitCode: null, evidenceDigest: null,
               provenanceDigest: null, bundleDigest: null, certCount: null,
               requiredLegs: null, legs: null}
    }' > "$BUNDLE_SUMMARY"
  BUNDLE_STATUS="$(jq -r '.status' "$BUNDLE_SUMMARY")"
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
  --arg contract_mode "$CONTRACT_MODE" \
  --arg subject_binding "$SUBJECT_BINDING" \
  --arg runtime_lane "$RUNTIME_LANE" \
  --arg runtime_lanes "$RUNTIME_LANES" \
  --arg scope_lock_source "$SCOPE_LOCK_SOURCE" \
  --arg scope_lock_sha256 "$SCOPE_LOCK_SHA" \
  --arg runtime_contract_sha256 "$MANIFEST_RUNTIME_CONTRACT_SHA" \
  --argjson ci_result_valid "$CI_RESULT_VALID" \
  --argjson state_persisted "$STATE_PRESENT" \
  --arg evidence_verifier_sha256 "$MANIFEST_EVIDENCE_VERIFIER_SHA" \
  --arg verifier_build_id "$MANIFEST_VERIFIER_BUILD_ID" \
  --slurpfile runtime_bootstrap "$RUNTIME_BOOTSTRAP_SUMMARY" \
  --slurpfile replay_prerequisites "$REPLAY_PREREQ_SUMMARY" \
  --slurpfile diagnostics_summary "$DIAGNOSTICS_SUMMARY" \
  --slurpfile capsule_summary "$CAPSULE_SUMMARY" \
  --slurpfile bundle_summary "$BUNDLE_SUMMARY" \
  --slurpfile verdict_authority_summary "$VERDICT_AUTHORITY_SUMMARY" \
  '{
    schemaVersion: "axiom.github.diagnostic.v1",
    axiomRelease: {
      tag: $axiom_release_tag,
      tarball: $tarball,
      tarballSha256: $tarball_sha256,
      manifestSha256: $manifest_sha256,
      axSha256: $ax_sha256,
      sourceCommit: $source_commit,
      runtimeContractSha256: $runtime_contract_sha256,
      evidenceVerifierSha256: $evidence_verifier_sha256,
      verifierBuildId: $verifier_build_id
    },
    subject: {
      repository: $subject_repository,
      commit: $subject_commit,
      bindingMode: $subject_binding
    },
    proposals: {
      path: $proposals_path,
      sha256: $proposals_sha256
    },
    runtimeLane: (if $runtime_lane == "" then null else $runtime_lane end),
    runtimePreflightLanes: ($runtime_lanes | split(",") | map(select(length > 0))),
    scopeLock: {
      source: $scope_lock_source,
      sha256: $scope_lock_sha256
    },
    verdictAuthority: ($verdict_authority_summary[0] // null),
    result: {
      exitCode: ($exit_code | tonumber),
      verdict: $verdict,
      contractMode: $contract_mode,
      canonicalCiResultValid: $ci_result_valid
    },
    statePersisted: $state_persisted,
    runtimeBootstrap: ($runtime_bootstrap[0] // null),
    replay: ($replay_prerequisites[0] // null),
    diagnostics: ($diagnostics_summary[0] // null),
    capsule: ($capsule_summary[0] // null),
    bundle: ($bundle_summary[0] // null)
  }' > "$DIAG_DIR/diagnostic.json" \
  || fail "failed to write diagnostic.json"

# --- 3e. Verdict-authority binding (fail closed, no verdict) ------------------
# The record was projected from Core's display rollup above; here it is bound
# to the persisted diagnostic.json, ci-result.json, proposals bytes and the
# seeded scope-lock bytes. Any disagreement fails closed without a verdict:
# the canonical ci-result is retained only as ci-result.rejected.json, the
# diagnostic result becomes UNKNOWN, and the adapter exits non-zero.
if [ "$CI_RESULT_VALID" = "true" ]; then
  AUTHORITY_SCOPE_LOCK="$STATE_DIR/data/verification_scope.lock"
  if ! verdict_authority_validate "$VERDICT_AUTHORITY" "$CI_RESULT_PATH" \
        "$DIAG_DIR/diagnostic.json" "$PROPOSALS_COPY" "$AUTHORITY_SCOPE_LOCK"; then
    if [ "$VERDICT_AUTHORITY" = "scope-lock" ]; then
      AUTHORITY_ERROR="verdict authority binding failed: the Rust-lane result under scope-lock authority does not bind the scope lock's rust_targets to the verified units and the advisory (INCAPABLE, not attempted, non-malformed) propositions; refusing to report a PASS attributed to an unattempted or malformed proposition (see ci-result.rejected.json display and verdict-authority.json)"
    elif [ "$VERDICT_AUTHORITY" = "undeclared" ]; then
      AUTHORITY_ERROR="verdict authority binding failed: verdict authority is undeclared (rust-lane without a workspace scope-lock-path); refusing to attribute a canonical verdict to an undeclared authority (see ci-result.rejected.json and verdict-authority.json)"
    else
      AUTHORITY_ERROR="verdict authority binding failed: the proposition-driven result does not show every proposition CAPABLE, attempted and NOT_DISPROVED bound to a verified unit for PASS; refusing to report PASS over an unattempted or INCAPABLE proposition (see ci-result.rejected.json display and verdict-authority.json)"
    fi
    mv "$CI_RESULT_PATH" "$DIAG_DIR/ci-result.rejected.json" 2>/dev/null || true
    CI_RESULT_PATH=""
    CI_RESULT_VALID="false"
    ACCOUNTING_BROKEN="true"
    VERDICT="UNKNOWN"
    jq --arg detail "$AUTHORITY_ERROR" '
      .result.verdict = "UNKNOWN" |
      .result.canonicalCiResultValid = false |
      .result.verdictAuthorityBinding = {valid: false, detail: $detail}
    ' "$DIAG_DIR/diagnostic.json" > "$DIAG_DIR/diagnostic.json.tmp" \
      && mv "$DIAG_DIR/diagnostic.json.tmp" "$DIAG_DIR/diagnostic.json"
    fail "$AUTHORITY_ERROR"
  fi
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## Axiom verification"
    echo ""
    echo "| field | value |"
    echo "|---|---|"
    echo "| axiom release | \`$TAG\` |"
    echo "| subject | \`$SUBJECT_REPOSITORY@$SUBJECT_COMMIT\` |"
    echo "| subject binding | \`$SUBJECT_BINDING\` |"
    if [ -n "$RUNTIME_LANE" ]; then
      echo "| runtime lane | \`$RUNTIME_LANE\` |"
    fi
    echo "| scope lock | \`$SCOPE_LOCK_SOURCE\` (\`$SCOPE_LOCK_SHA\`) |"
    if [ -f "$VERDICT_AUTHORITY_SUMMARY" ]; then
      verdict_authority_summary_rows "$DIAG_DIR/diagnostic.json" || true
    fi
    echo "| proposals sha256 | \`$PROPOSALS_SHA\` |"
    echo "| ax prove exit code | \`$AX_EXIT\` |"
    if [ "$CI_RESULT_VALID" = "true" ]; then
      echo "| canonical CI result verdict | \`$VERDICT\` (axiom.ci-result.v1) |"
    else
      echo "| verdict (exit projection) | \`$VERDICT\` |"
    fi
    echo "| proof state persisted | \`$STATE_PRESENT\` |"
    if [ -f "$RUNTIME_BOOTSTRAP_SUMMARY" ]; then
      echo "| runtime bootstrap | \`$(jq -r '.status' "$RUNTIME_BOOTSTRAP_SUMMARY")\` (\`$(jq -r '.provisionedCount' "$RUNTIME_BOOTSTRAP_SUMMARY")\`/$(jq -r '.componentCount' "$RUNTIME_BOOTSTRAP_SUMMARY") provisioned; manifest-driven, Core preflight authoritative) |"
    fi
    if [ -f "$REPLAY_PREREQ_SUMMARY" ]; then
      echo "| replay prerequisites | required=\`$(jq -r '.required' "$REPLAY_PREREQ_SUMMARY")\`; dependency roots=\`$(jq -r '.dependencyRoots.source' "$REPLAY_PREREQ_SUMMARY")/$(jq -r '.dependencyRoots.status' "$REPLAY_PREREQ_SUMMARY")\` |"
    fi
    if [ "$DIAGNOSTICS_PRESENT" = "true" ] && [ "$DIAGNOSTICS_VALID" = "true" ]; then
      echo "| Core diagnostics | \`$(jq -r '.annotationCount' "$DIAGNOSTICS_SUMMARY")\` annotation(s) emitted, \`$(jq -r '.omittedCount' "$DIAGNOSTICS_SUMMARY")\` omitted (cap) |"
    elif [ "$DIAGNOSTICS_PRESENT" = "true" ]; then
      echo "| Core diagnostics | present but invalid (ignored) |"
    fi
    if [ "$CAPSULE_STATUS" = "produced" ]; then
      echo "| Core evidence capsule | produced (\`capsule-verify\` \`$CAPSULE_VERDICT\`; integrity \`$CAPSULE_CAPSULE_INTEGRITY\`; completeness \`$CAPSULE_ASSESSMENT_COMPLETENESS\`; claim \`$CAPSULE_CLAIM_STATUS\`; provenance \`$CAPSULE_PROVENANCE_STATUS\`) — non-authority |"
    else
      echo "| Core evidence capsule | not produced (\`$CAPSULE_STATUS\`; opt-in \`$CAPSULE_FOLLOWUP_INPUT\`) — non-authority |"
    fi
    if [ "$BUNDLE_STATUS" = "produced" ]; then
      echo "| Core evidence bundle | produced (\`evidence-verify verify --profile core\` PASS; certs \`$BUNDLE_CERT_COUNT\`; evidence \`$BUNDLE_EVIDENCE_DIGEST\`) — non-authority |"
    else
      echo "| Core evidence bundle | not produced (\`$BUNDLE_STATUS\`; opt-in \`$BUNDLE_FOLLOWUP_INPUT\`) — non-authority |"
    fi
    echo ""
    if [ "$CI_RESULT_VALID" = "true" ]; then
      echo "The verdict above is Core's canonical \`runOutcome.verdict\` from \`ax report --ci-result\` (axiom.ci-result.v1), not an independent judgement by this Action."
    else
      echo "The verdict above is a projection of Axiom's documented CLI exit state, not an independent judgement by this Action."
    fi
  } >> "$GITHUB_STEP_SUMMARY"
fi

DIAG_ANNOTATION_COUNT="$(jq -r '.annotationCount // 0' "$DIAGNOSTICS_SUMMARY")"
DIAG_OMITTED_COUNT="$(jq -r '.omittedCount // 0' "$DIAGNOSTICS_SUMMARY")"
finalize_outputs "$AX_EXIT" "$VERDICT" "$STATE_PATH" "$CI_RESULT_PATH" \
  "$DIAG_ANNOTATION_COUNT" "$DIAG_OMITTED_COUNT" \
  "$CAPSULE_STATUS" "$CAPSULE_PATH" "$CAPSULE_VERDICT" \
  "$CAPSULE_CAPSULE_INTEGRITY" "$CAPSULE_CLAIM_STATUS" \
  "$CAPSULE_ASSESSMENT_COMPLETENESS" "$CAPSULE_CLAIM_ASSESSMENTS" \
  "$CAPSULE_PROVENANCE_STATUS" \
  "$BUNDLE_STATUS" "$BUNDLE_PATH" "$BUNDLE_VERIFY_EXIT" \
  "$BUNDLE_EVIDENCE_DIGEST" "$BUNDLE_PROVENANCE_DIGEST" "$BUNDLE_BUNDLE_DIGEST" \
  "$BUNDLE_CERT_COUNT" "$BUNDLE_REQUIRED_LEGS"

if [ "$ACCOUNTING_BROKEN" = "true" ]; then
  echo "::error::Axiom run accounting broken (ax prove exit $AX_EXIT; see diagnostic directory)"
  exit 1
fi

exit "$AX_EXIT"
