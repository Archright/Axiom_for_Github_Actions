# Integration Contract

Status: **Initial contract for the minimal skeleton**, derived from observed
Axiom Core behavior at release **v0.7.1** (tag `v0.7.1`, source commit
`ef41100ef0ef31214acb880855e24fa78d1d06ef`, 2026-12-09) and the Core `main`
inspection at `d91b6f788...` (2026-12-25, 1288 commits ahead). Items marked
`UNKNOWN` are not contracted and must not be relied on.

## 1. What is contracted today

### 1.1 Release inputs

| Input | Contract |
|---|---|
| `axiom-release-tag` | Official release tag `vX.Y.Z` from `Archright/Axiom`. |
| Required assets | `axiom-bundle-vX.Y.Z-linux-x86_64.tar.gz`, `manifest.json`, `SHA256SUMS`, `attestation-bundle.jsonl`. |
| Manifest | `schemaVersion: axiom.release-bundle.manifest.v1`; fields verified: `tag`, `platform`, `bundlePath`, `bundleSha256`, `sourceCommit`, `binarySha256`. |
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
Outputs: `exit-code`, `verdict`, `report-path`.

`proposals-path` and `subject-path` are workspace-relative and must not escape
the workspace. Subject identity is the 40-hex SHA-1 HEAD of `subject-path`
(default: workspace root) and `subject-repository` (default:
`github.repository`). A SHA-256 checkout is rejected fail-closed. State and
proposals copies live outside the subject tree; the subject checkout is not
modified by the Action.

### 1.5 Diagnostic artifact

The uploaded **Axiom CI Diagnostic Artifact** contains:

- `diagnostic.json` (`schemaVersion: axiom.github.diagnostic.v1`)
- `attestation-verified.json` (output of `gh attestation verify --format json`)
- `ax-version.txt`
- `ax_prove.log`
- `proposals.json` + `proposals.sha256`
- `ax_proof_state.json` when persisted

This artifact is **diagnostic**, not an evidence/certificate product. Its
`diagnostic.json` is this repository's own schema; it is not a Core document.

## 2. Explicit non-contracts

- The Action does not expose unsupported interfaces (no `subject-commit`
  override, no dynamic binding flag, no evidence/replay flag).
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
  install it.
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
| P1 | Official dynamic GitHub subject binding | Propositions require an exact 40-hex commit; env only cross-checks; `--subject/--spec/--witness` (ADR-0124) added after v0.7.1 and still requires the document to match. |
| P2 | Canonical external-subject `ax report --json` / stable machine-readable verdict interface | Report requires Axiom root + scope lock + journal; `metrics.vkd` is Axiom-root scoped; state file shape is internal. |
| P3 | Reproducible runtime provisioning and official preflight | Runtime versions are prose only; no preflight command; bundle manifest has no toolchain list; replay deps (`replay-dep-pins`) not bundled. Observed on hosted ubuntu-24.04: `libpcre3` is absent and `ax` fails to start with `could not load: libpcre.so(.3|.1|)`. |
| P4 | Evidence Bundle v2 / replay distribution | `evidence-verify` not in official release assets; standalone replay CLI absent. |
| P5 | Public stable JSON schema / minimum fields | Report document is `axiom.report.v1` but no published schema; state file is not a contract surface. |
| P6 | Source location / annotation fields | No stable file:line fields in canonical report/display units. |

## 6. Compatibility changes

Any change to the Action interface, output semantics, or verified release layout
requires:

1. Updating this contract and `docs/architecture.md`.
2. Verification against an actual official release artifact.
3. A new ADR if an alternative integration mechanism is introduced.
