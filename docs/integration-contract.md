# Integration Contract

Status: **Current adapter contract**, derived from observed Axiom Core behavior at
release **v0.7.1** (tag `v0.7.1`, source commit
`ef41100ef0ef31214acb880855e24fa78d1d06ef`, 2026-12-09) and from the Core `main`
contract documents and a locally built Core `main` bundle at
`26f8c554be8881bb69caa5d53e85793e8e15711f` (2026-12-26):
`docs/spec/ci_result_contract.md`, `docs/spec/runtime_contract.md`, and
`docs/spec/schemas/axiom.ci-result.v1.schema.json`. Items marked `UNKNOWN` are not
contracted and must not be relied on.

The adapter selects its contract mode from the verified manifest alone:

- **`legacy`** (manifest has no `runtimeContractSha256`; e.g. official `v0.7.1`):
  the static declared-pin path and mechanical exit projection below.
- **`ci-result`** (manifest carries `runtimeContractSha256`): Core's P1/P2/P3/P5
  contract surface as described in §1.6. No official release carrying these fields
  exists yet; the mode has been exercised against a locally built Core `main`
  bundle only. CI jobs pinned to `v0.7.1` therefore still exercise `legacy`.

## 1. What is contracted today

### 1.1 Release inputs

| Input | Contract |
|---|---|
| `axiom-release-tag` | Official release tag `vX.Y.Z` from `Archright/Axiom`. |
| Required assets | `axiom-bundle-vX.Y.Z-linux-x86_64.tar.gz`, `manifest.json`, `SHA256SUMS`, `attestation-bundle.jsonl`. |
| Manifest | `schemaVersion: axiom.release-bundle.manifest.v1`; fields verified: `tag`, `version`, `platform`, `bundlePath`, `bundleSha256`, `sourceCommit`, `binarySha256`, and (when present) 64-hex `runtimeContractSha256`. |
| Release immutability | Core's release workflow asserts `immutable == true` after publish. Immutability protects releases published after the setting was enabled; it does not retroactively protect older releases. |
| Trust root | Tarball artifact attestation, verified with `gh attestation verify` (signer workflow pinned, source ref pinned, predicate type `https://slsa.dev/provenance/v1`, self-hosted runners denied). |
| Secondary checks | `SHA256SUMS` consistency; manifest↔attestation binding; extracted `ax` hash; safe tar entry names; `.axiom_root`, `data/verification_scope.lock`, `data/baseline.json` presence. |

### 1.2 Execution contract

- Entry command (v0.7.1 surface):
  `ax prove --proposals <file> --project <workspace>` with
  `AXIOM_STATE_DIR=<state>`, `AXIOM_SUBJECT_REPOSITORY=<owner/repo>`,
  `AXIOM_SUBJECT_COMMIT=<40-hex>`.
- `--project` requires `AXIOM_STATE_DIR` (fail-closed otherwise).
- State is persisted at `$AXIOM_STATE_DIR/logs/ax_proof_state.json`.
- `ax prove` has **no `--json` flag** (unknown option, exit 3). Logs go to
  stderr; stdout carries no JSON for `prove`.
- Propositions schema v2:
  - `schema_version == 2`, non-empty `propositions` (≤32), unique `id` (≤128),
    optional `source_location {file,line}` and `explanation`.
  - `subject.repository` must match `AXIOM_SUBJECT_REPOSITORY` when set.
  - `subject.commit` must be an exact 40-hex commit and must match
    `AXIOM_SUBJECT_COMMIT` when set.
  - Document-level rejection reasons (all exit 3): `BAD_SCHEMA`,
    `NO_PROPOSALS`, `SUBJECT_MISMATCH`, `MULTIPLE_TARGETS`.
  - Per-proposition `INCAPABLE{UNKNOWN_SPEC|UNSUPPORTED_LOGIC|LANE_NOT_EQUIPPED}`
    is **not** a rejection; the run continues.

### 1.3 Exit-state contract (5-state)

Axiom Core's exit mapping (`src/cli/cli_outcome.nim`):

| `ax prove` exit | Core state | Meaning | Adapter output |
|---|---|---|---|
| 0 | `SUCCESS` | Verification ran; `runOutcome.verdict = PASS` | `PASS` |
| 1 | `VERIFICATION_FAILURE` | Verification result: `FAIL`, `BLOCKED`, or `INCONCLUSIVE` (including all-`INCAPABLE` runs) | `VERIFICATION_FAILURE` |
| 2 | `INTERNAL_ERROR` | Engine internal error / canonical refusal | `INTERNAL_ERROR` |
| 3 | `INVALID_INPUT` | Input rejected (`BAD_SCHEMA`, `NO_PROPOSALS`, `SUBJECT_MISMATCH`, `MULTIPLE_TARGETS`) | `INVALID_INPUT` |
| 4 | `NOT_CURRENT` | Artifact valid but not current product truth | `NOT_CURRENT` |
| other / signal | out of contract | Not a verification result | `UNKNOWN` |

- Exit 0/1 are the only in-contract verification completions. If either occurs
  without a persisted proof state, the run is treated as broken and the Action
  exits non-zero.
- Exit 1 collapses three Core verdicts. The adapter deliberately does **not**
  split it by reading internal state as authority. `runOutcome.verdict` in
  Core's report/state is authoritative; `gateVerdict` is a serialization
  projection (`PASS` iff `verdict == PASS`, else `FAIL`) and must not be combined
  with `verdict`.
- All-`INCAPABLE` and unresolved runs produce no `display.units[]`; only
  `display.propositions[]` rollup exists, with `runOutcome.verdict =
  INCONCLUSIVE` and exit 1. `program exit 0` does not mean "all propositions
  proved" in general; only exit 1 covers these cases.

### 1.4 Action interface

Inputs: `axiom-release-tag`, `proposals-path`, `subject-path`,
`subject-repository`, `artifact-name`.
Outputs: `exit-code`, `verdict`, `report-path`, `ci-result-path`.

- `exit-code` is always the exact `ax prove` process exit code.
- `verdict`: in `ci-result` mode, Core's `runOutcome.verdict` from the validated
  `axiom.ci-result.v1` document (`PASS`/`FAIL`/`BLOCKED`/`INCONCLUSIVE`); in
  `legacy` mode, the mechanical exit projection in §1.3.
- `ci-result-path`: in `ci-result` mode, path to the validated
  `axiom.ci-result.v1` document in the diagnostic directory; empty in `legacy`
  mode or when the result document was not valid.

`proposals-path` and `subject-path` are workspace-relative and must not escape
the workspace. Subject identity is the 40-hex SHA-1 HEAD of `subject-path`
(default: workspace root) and `subject-repository` (default:
`github.repository`). A SHA-256 checkout is rejected fail-closed. State and
proposals copies live outside the subject tree; the subject checkout is not
modified by the Action.

### 1.5 Diagnostic artifact

The uploaded **Axiom CI Diagnostic Artifact** contains:

- `diagnostic.json` (`schemaVersion: axiom.github.diagnostic.v1`), including
  `axiomRelease.runtimeContractSha256`, `subject.bindingMode`,
  `result.contractMode` (`legacy` or `ci-result`), and
  `result.canonicalCiResultValid`
- `attestation-verified.json` (output of `gh attestation verify --format json`)
- `ax-version.txt`
- `ax_prove.log`
- `proposals.json` + `proposals.sha256`
- `ax_proof_state.json` when persisted
- in `ci-result` mode: `axiom.runtime-contract.json`,
  `runtime-preflight.json` (+ `.err`), `ci-result.json` (+ `.err` when present)
  when emitted

This artifact is **diagnostic**, not an evidence/certificate product. Its
`diagnostic.json` is this repository's own schema; it is not a Core document.
`ci-result.json`, when validated, is Core's canonical document produced by
`ax report --ci-result`.

### 1.6 Core CI contract mode (`ci-result`)

Activated only when the verified release manifest carries a 64-hex
`runtimeContractSha256`. The adapter then:

1. Requires `config/runtime/axiom.runtime-contract.json` in the bundle and
   verifies its SHA-256 equals `manifest.runtimeContractSha256`.
2. Runs `AXIOM_ROOT=<bundle> ax version --preflight --json` (no lanes) and
   validates `axiom.runtime-preflight.v1`: schema id, `producer.name == "ax"`,
   `producer.axiomVersion == <tag version>`, `contract.schemaVersion ==
   "axiom.runtime-contract.v1"`, `contract.axiomVersion`, `platform.id ==
   "linux-x86_64"`, `supportedPlatform == true`, `status == "READY"`,
   `ok == true`, empty `lanes`/`blockers`, and array `components`. A non-zero
   preflight exit or any validation failure fails closed before `ax prove`
   (`exit-code` empty, `verdict=UNKNOWN`).
3. Runs
   `AXIOM_STATE_DIR=<state> AXIOM_SUBJECT_REPOSITORY=<slug> ax prove --proposals <copy> --project <subject> --subject-binding execution-bound --fresh`.
   Core measures the checkout identity (worktree root, clean tracked tree,
   HEAD commit, tree, normalized `origin` remote) and accepts a declared
   `subject.commit` that is exact or an ancestor of the measured HEAD.
   `AXIOM_SUBJECT_COMMIT` is intentionally not set: it requires exact equality
   with the declared claim and would reject the contract's ancestor case.
   Core refusals (e.g. `SUBJECT_MISMATCH`, dirty worktree, blob-pin mismatch)
   are exit 3 and are projected mechanically as `INVALID_INPUT` with no
   canonical CI result.
4. Only when `ax prove` exits 0 or 1 and proof state was persisted, runs
   `AXIOM_ROOT=<bundle> ax report --ci-result --state-file <state>
   --subject-root <subject>`. Consumes stdout only when exit is 0/1 and
   `axiom.ci-result.v1` validation passes:
   - `schemaVersion == "axiom.ci-result.v1"`, `state.schemaVersion ==
     "axiom.report.v1"`, 64-hex `state.canonicalRunDigest`;
   - `producer.name == "ax"`, `producer.axiomVersion` equals the release
     version, `producer.binarySha256` equals the extracted `ax` SHA-256;
   - `subject.commit == <checked-out HEAD>`, 40-hex `subject.tree`,
     `subject.bindingMode == "execution-bound"`;
   - `subject.subjectBinding` (`axiom.ci-subject-binding.v1`): mode and
     enforcement `execution-bound`, `claimsBoundToMeasurement == true`,
     `claimRelation` `exact` or `ancestor`, declared repository/commit present,
     measured commit/tree equal the checkout and measured repository matches
     `subject-repository` (case-insensitive);
   - `subjectStatus.matchesCurrent == true` and `subjectStatus.current`
     matches the checked-out commit/tree (`axiom.run-subject.v1`);
   - closed verdict vocabulary (`PASS`/`FAIL`/`BLOCKED`/`INCONCLUSIVE`),
     closed `basis`, `gateVerdict` consistent with verdict, boolean
     completeness fields, array `reuseConditions`, object `executionIdentity`,
     `exit.exitCode` 0/1 consistent with verdict, and `exit.axis` consistent
     with `exitCode`;
   - `ax report --ci-result` exit equals `ax prove` exit; exit 0 implies
     verdict `PASS`, exit 1 implies verdict != `PASS`.
   Then `verdict` is `runOutcome.verdict` verbatim and `ci-result-path` points
   to the document. Any validation or consistency failure removes the document
   and fails closed (`verdict=UNKNOWN`, `ci-result-path` empty, non-zero adapter
   exit).

If `ax prove` exits 2, 3, or 4 in `ci-result` mode, `ax report --ci-result` is
not invoked and the mechanical exit projection applies (`INTERNAL_ERROR`,
`INVALID_INPUT`, `NOT_CURRENT`). Unknown optional fields in the document are
ignored by the jq validation; required fields and closed vocabularies are
checked.

## 2. Explicit non-contracts

- The Action does not expose unsupported interfaces (no `subject-commit`
  override, no evidence/replay flag, no arbitrary `ax` flags). `--subject-binding
  execution-bound` and `ax report --ci-result` are invoked only in `ci-result`
  mode, after verifying the manifest carries `runtimeContractSha256`.
- `ax report --ci-result` is not invoked in `legacy` mode (v0.7.1 rejects it).
- `ax report --json` is not invoked by the adapter:
  - It requires `AXIOM_ROOT` with `.axiom_root`, a valid
    `data/verification_scope.lock`, and journal admission (`getCanonicalVkdMetrics`).
  - With `AXIOM_ROOT` set to the extracted bundle, it does run, but
    `metrics.vkd` reflects the bundle/repo scope and journal (v0.7.1 bundle
    scope has 18 symbols), **not** the external subject's results.
  - On Core `main`, report can additionally demote a previously `PASS` outcome
    to `INCONCLUSIVE` when `repoRoot` subject binding does not match the proof
    run subject. That behavior is not present in v0.7.1.
  - Therefore a canonical external-subject report/verdict interface is a Core
    prerequisite (§5).
- No GitHub Check annotations / file:line annotations: the canonical report
  and `display.units[]`/`display.propositions[]` carry no stable file/line
  fields. Overlay specs and proposition `source_location` are not a stable
  annotation contract.
- No Evidence Bundle v2 / `evidence-verify` / portable certificate: the
  `evidence-verify` binary is a Makefile target and not present in the v0.7.1
  release assets (despite a Core doc statement that it is distributed).
- No VKD claim about the subject.

## 3. Trust boundaries

- Caller-controlled inputs are data only; they are never executed.
- `ax` binary comes only from the verified tarball; never from workspace or
  caller artifacts.
- No secrets are required by the Action. Composite actions cannot access the
  `secrets` context; callers must pass any secret explicitly as an input/env.
- The Action's `GITHUB_TOKEN` use is limited to what the runner provides for
  public release downloads and artifact upload.

## 4. Platform compatibility

- Supported: GitHub-hosted `linux-x86_64` runners, bash, `git`, `curl`, `tar`,
  `sha256sum`, `jq`, `gh` (artifact attestation verification).
- Other platforms: no interface is exposed for them yet. Adding e.g.
  `linux-arm64` requires the matching Core release platform and explicit
  contract update.
- GHES is out of scope (artifact attestations and `actions/upload-artifact@v7`
  are github.com features).
- Caller reference format: full commit SHA. For this SHA-256 repository that is
  a 64-hex commit ID (supported by the Actions runner); third-party actions are
  pinned to their SHA-1 commit SHAs.
- Subject git object format: Axiom propositions schema v2 requires a 40-hex
  SHA-1 `subject.commit`. A SHA-256 subject checkout (64-hex HEAD) is rejected
  fail-closed by the adapter.
- Runtime: `libpcre3` (and, for full prove lanes, the Core-documented Nim/Z3/Lean
  toolchain) is a runner prerequisite, not provisioned by the Action. The hosted
  `ubuntu-24.04` image does not include `libpcre3` by default; callers must
  install it. On `ci-result` releases, `ax version --preflight --json` is the
  authority: it evaluates Core's runtime contract manifest and must report
  `READY` for `linux-x86_64` (REQUIRED: `z3` 4.13.3, `git`, `libpcre3`; `nim`
  and `lean` are CONDITIONAL and selected only by requested lanes; `jq` is
  `NOT_REQUIRED`).
- Repository protection: this repository's `main` branch and `v*` tags are
  protected by active rulesets (`main-branch-protection`,
  `release-tag-protection`). `main` requires a pull request and the
  `Static validation`, `Smoke run pinned Axiom release`, and
  `Real public SHA-1 subject verification` checks; `v*` tag
  creation/update/deletion is restricted. Both rulesets have no bypass actors.
  The setup is documented in `docs/architecture.md` §6.

## 5. Core prerequisites (not actionable in this repository)

| # | Prerequisite | Current evidence |
|---|---|---|
| P1 | Official execution-bound subject binding | **Implemented on Core `main`** `26f8c554...` (`ax prove --subject-binding execution-bound`, measured checkout identity, exact/ancestor claim relation, fail-closed `SUBJECT_MISMATCH`/`SUBJECT_BINDING_*`); consumed by this adapter in `ci-result` mode. **Not yet in an official release**: v0.7.1 still rejects `--subject-binding` (unknown option, exit 3). |
| P2 | Canonical external-subject CI result | **Implemented on Core `main`** (`ax report --ci-result`, `axiom.ci-result.v1`, closed option set, exit 3 lookup failures, exit 0/1 result documents); consumed verbatim by this adapter in `ci-result` mode. Not yet in an official release (v0.7.1 has no `--ci-result`). |
| P3 | Official runtime contract and preflight | **Implemented on Core `main`** (`axiom.runtime-contract.v1`, `ax version --preflight [--json]`, bundle `config/runtime/axiom.runtime-contract.json` digest-bound by `manifest.runtimeContractSha256`); consumed by this adapter in `ci-result` mode. Not yet in an official release; v0.7.1 ignores `--preflight` (legacy `ax version` output), so the adapter gates the new mode on the manifest field, not on the flag. |
| P4 | Evidence Bundle v2 / replay distribution | Open. `evidence-verify` not in official release assets; standalone replay CLI absent. |
| P5 | Public stable JSON schema / minimum fields | **Implemented on Core `main`**: `docs/spec/ci_result_contract.md`, `docs/spec/schemas/axiom.ci-result.v1.schema.json`, contract tests. Not yet in an official release. |
| P6 | Source location / annotation fields | Open. No stable file:line fields in canonical report/display units; not a GitHub annotation contract. |

P1/P2/P3/P5 remaining work is owned by Core: version bump and official
`release-ship` dispatch so a release carries `runtimeContractSha256` and the new
surfaces. Until then, the adapter's CI pins v0.7.1 and exercises `legacy`; the
`ci-result` path is covered by unit tests (`tests/test_ci_contract.sh`) and was
verified locally against a Core `main` bundle (`26f8c554...`, built `ax` SHA-256
`ceedccb7...`). Note that on Core `main`, a subject tree that contains a module
governed by a presence-optional Core overlay with a blob pin from another commit
is refused by Core (exit 3) before verification; the adapter surfaces that as
`INVALID_INPUT` with no CI result.

## 6. Compatibility changes

Any change to the Action interface, output semantics, or verified release layout
requires:

1. Updating this contract and `docs/architecture.md`.
2. Verification against an actual official release artifact.
3. A new ADR if an alternative integration mechanism is introduced.
