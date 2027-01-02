# Integration Contract

Status: **Current adapter contract**, derived from observed Axiom Core behavior at
release **v0.9.1** (tag `v0.9.1`, source commit
`0e86d5e04351f294c3eeffa477e148e2b57438ef`, 2026-12-28, immutable), building on
releases **v0.9.0**, **v0.8.1**, **v0.8.0**, **v0.7.3**, **v0.7.2** and
**v0.7.1**, plus the Core contract documents (`docs/spec/ci_result_contract.md` §3.8,
`docs/spec/runtime_contract.md`, `docs/spec/evidence_capsule_contract.md`
§3.4/§4.4, `docs/spec/schemas/axiom.ci-result.v1.schema.json`, and
`docs/spec/schemas/axiom.cert-capsule-verify.v1.schema.json`). Items marked
`UNKNOWN` are not contracted and must not be relied on.

The adapter selects its contract mode from the verified manifest alone:

- **`legacy`** (manifest has no `runtimeContractSha256`; e.g. official `v0.7.1`):
  the static declared-pin path and mechanical exit projection below.
- **`ci-result`** (manifest carries `runtimeContractSha256`; official `v0.7.2`
  and later): Core's P1/P2/P3/P5 contract surface as described in §1.6, the
  optional P6 `diagnostics` surface (§1.6.1) on `v0.7.3` and later, and the
  optional P4 evidence-capsule follow-up (§1.6.2) on `v0.8.0` and later. CI jobs
  pinned to `v0.8.0` exercise this mode end to end.

Release-bundle facts verified for v0.8.0 (from the GitHub release assets):

| Field | Value |
|---|---|
| `manifest.version` / `tag` | `0.8.0` / `v0.8.0` |
| `sourceCommit` / `buildSha` | `01d1055f90c13b4db51c62e2b34dd7722fcca4bb` |
| `bundleSha256` | `0e22971ea21c2830f70f193bc15fce103e0b907222ee0dd4497832845639fc2a` |
| `binarySha256` | `bddb819409377228ef2d45b5e43fa0ede5221a7bccd50d7681e7329b186bcbd5` |
| `runtimeContractSha256` | `eec3bae4976a436e9faf1945e2c93d460fb93467f4d52d5a33e9e4af02493b58` |
| `manifest.json` sha256 | `db74fda7c16952fd46694c4c25b3270bdb80d07b7a29f0f3be345dabf3fe671f` |
| bundled `config/runtime/axiom.runtime-contract.json` `axiomVersion` | `0.8.0` (sha256 matches `runtimeContractSha256`) |
| `ax version --preflight --json` on linux-x86_64 | `READY`, `ok=true`, `blockers=[]`, `lanes=[]` |
| new on top of v0.7.3 | separate evidence-capsule CLI surfaces (`ax cert capsule-export`, `ax cert capsule-verify --json`, `axiom.cert-capsule-verify.v1`); `ax prove --capsule-out` removed (unknown option, exit 3) |

Release-bundle facts verified for v0.7.3 (from the GitHub release assets):

| Field | Value |
|---|---|
| `manifest.version` / `tag` | `0.7.3` / `v0.7.3` |
| `sourceCommit` / `buildSha` | `9ca38028b784b55a7ebe1494ae240c77afe71135` |
| `bundleSha256` | `2a4d441e563761a1204cf1fa07670ba317c48be3b69811ae359e7600f4b88c4a` |
| `binarySha256` | `d750f2e3287657f7dcb145ee6eb110b28ab0a474aafe78567c0f18c307c65e96` |
| `runtimeContractSha256` | `efe6e6c7178f3fd3652be53b4cacd1112842ffdf190d164a8e699e35e5b59434` |
| bundled `config/runtime/axiom.runtime-contract.json` `axiomVersion` | `0.7.3` (sha256 matches `runtimeContractSha256`) |
| `ax version --preflight --json` on linux-x86_64 | `READY`, `ok=true`, `blockers=[]`, `lanes=[]` |
| new on top of v0.7.2 | optional `diagnostics` block (`axiom.ci-diagnostics.v1`) in `ax report --ci-result` |

Release-bundle facts verified for v0.7.2 (from the GitHub release assets):

| Field | Value |
|---|---|
| `manifest.version` / `tag` | `0.7.2` / `v0.7.2` |
| `sourceCommit` / `buildSha` | `7b1130137af3188f679fc6b66fbf38f1a317aac9` |
| `bundleSha256` | `c9bbda5f4846a261ddbd290df5ef0af02c8d8c83e9e33f4aa11e2d60e3697c09` |
| `binarySha256` | `9db3bf48659ed1e65df3b0b403544d2a85a1cb46eda3ea8a24814d9d6b3e87b9` |
| `runtimeContractSha256` | `e9848f2f67836b6058375432312d72e4def276faa0143b601e988c515733616f` |
| bundled `config/runtime/axiom.runtime-contract.json` `axiomVersion` | `0.7.2` (sha256 matches `runtimeContractSha256`) |
| `ax version --preflight --json` on linux-x86_64 | `READY`, `ok=true`, `blockers=[]`, `lanes=[]` |
| new bundle spec | `config/spec/nim_libp2p_ticket_wait_truncation.json` (not in v0.7.1) |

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

- Entry command, `legacy` mode (v0.7.1 and earlier):
  `ax prove --proposals <file> --project <workspace>` with
  `AXIOM_STATE_DIR=<state>`, `AXIOM_SUBJECT_REPOSITORY=<owner/repo>`,
  `AXIOM_SUBJECT_COMMIT=<40-hex>`. On v0.7.2 releases the adapter does not use
  this path (§1.6); the flags and static defaults are unchanged in Core.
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
`subject-repository`, `runtime-lane` (empty or `rust-lane`; empty auto-selects
`rust-lane` for a subject checkout containing `Cargo.toml`; a replay-stamping
spec additionally selects the contract lane for `nim` automatically),
`scope-lock-path` (optional workspace-relative customer scope lock seeded at
`$AXIOM_STATE_DIR/data/verification_scope.lock` instead of the bundle lock),
`artifact-name`, `capsule-followup` (opt-in, default `false`),
`bundle-followup` (opt-in, default `false`).
Outputs: `exit-code`, `verdict`, `report-path`, `ci-result-path`,
`diagnostics-annotation-count`, `diagnostics-omitted-count`, `capsule-status`,
`capsule-path`, `capsule-verdict`, `capsule-integrity`, `capsule-claim-status`,
`capsule-assessment-completeness`, `capsule-claim-assessments`,
`capsule-provenance-status`, `bundle-status`, `bundle-path`,
`bundle-verify-exit`, `bundle-evidence-digest`, `bundle-provenance-digest`,
`bundle-digest`, `bundle-cert-count`, `bundle-required-legs`.

- `exit-code` is always the exact `ax prove` process exit code.
- `verdict`: in `ci-result` mode, Core's `runOutcome.verdict` from the validated
  `axiom.ci-result.v1` document (`PASS`/`FAIL`/`BLOCKED`/`INCONCLUSIVE`); in
  `legacy` mode, the mechanical exit projection in §1.3.
- `ci-result-path`: in `ci-result` mode, path to the validated
  `axiom.ci-result.v1` document in the diagnostic directory; empty in `legacy`
  mode or when the result document was not valid.
- `diagnostics-annotation-count` / `diagnostics-omitted-count`: counts of
  GitHub workflow annotations emitted from Core's optional
  `axiom.ci-diagnostics.v1` block and of items not emitted because the
  per-severity platform cap (10) was reached. Both are `0` when the release or
  the result carries no valid diagnostics block; see §1.6.1. Annotations are
  non-authority and never change `verdict` or `exit-code`.
- `capsule-status` / `capsule-path` / `capsule-verdict` /
  `capsule-integrity` / `capsule-claim-status` /
  `capsule-assessment-completeness` / `capsule-claim-assessments` /
  `capsule-provenance-status`: non-authority evidence capsule follow-up
  results (§1.6.2). `capsule-status` is `unsupported` on releases before
  `v0.8.0`, `not-attempted` when the `capsule-followup` opt-in input is not
  `true`, when prove did not complete in-contract (exit 0/1 with a persisted
  state), or when the run accounting is broken; `produced` when both
  `ax cert capsule-export` and `ax cert capsule-verify` PASS; and
  `not-produced` when export is refused or verification fails. The other
  capsule outputs are populated verbatim from Core's validated verify document
  only when `capsule-status` is `produced`, and are empty otherwise. Capsule
  results never change `verdict` or `exit-code`.
- `bundle-status` / `bundle-path` / `bundle-verify-exit` /
  `bundle-evidence-digest` / `bundle-provenance-digest` / `bundle-digest` /
  `bundle-cert-count` / `bundle-required-legs`: non-authority Evidence Bundle v2
  follow-up results (§1.6.3). `bundle-status` is `unsupported` on releases
  before `v0.9.0` (no `manifest.evidenceVerifierSha256`), `not-attempted` when
  the `bundle-followup` opt-in input is not `true`, when prove did not complete
  in-contract (exit 0/1 with a persisted state), or when the run accounting is
  broken; `produced` when the canonical certificate export, the Evidence Bundle
  export, and `evidence-verify verify --profile core` all PASS; and
  `not-produced` when any step is refused. The other bundle outputs are
  populated from Core's validated `axiom.evidence-bundle.verify.v1` outcome
  only when `bundle-status` is `produced`, and are empty otherwise. Bundle
  results never change `verdict` or `exit-code`.

`proposals-path`, `subject-path`, and `scope-lock-path` are workspace-relative
and must not escape the workspace. Subject identity is the 40-hex SHA-1 HEAD of
`subject-path` (default: workspace root) and `subject-repository` (default:
`github.repository`). A SHA-256 checkout is rejected fail-closed. State and
proposals copies live outside the subject tree; the subject checkout is not
modified by the Action. The `scope-lock-path` file is copied verbatim into the
state root; Core remains the validator of the lock bytes.

### 1.5 Diagnostic artifact

The uploaded **Axiom CI Diagnostic Artifact** contains:

- `diagnostic.json` (`schemaVersion: axiom.github.diagnostic.v1`), including
  `axiomRelease.runtimeContractSha256`, `subject.bindingMode`,
  `runtimeLane` (`rust-lane` or `null`), `runtimePreflightLanes` (ordered
  contract lanes requested from preflight, including any contract-derived
  replay lane), `scopeLock` (`source`:
  `bundle`/`workspace`, `sha256`), `verdictAuthority`
  (`axiom.github.verdict-authority.v1`; see §1.6.4: `kind`
  `scope-lock`/`propositions`/`undeclared`, `proposalsRole`
  `advisory`/`authority`, bound `scopeLock` source/sha256, and the verbatim
  `propositions.entries` projected from Core's display rollup),
  `result.contractMode` (`legacy` or
  `ci-result`), `result.canonicalCiResultValid`, `replay` (the
  `replay-prerequisites.json` summary), `diagnostics` (the adapter's own emission
  summary: `present`, `valid`, `totalCount`, `itemsCount`, `annotationCount`,
  `omittedCount`, `emittedBySeverity`, `omittedBySeverity`), and `capsule` (the
  adapter's own summary of the optional capsule follow-up: `optIn`,
  `supported`, `attempted`, `status`, `capsulePath`, validated `export` and
  `verify` fields (`capsuleIntegrity`, `claimStatus`,
  `assessmentCompleteness`, `claimAssessments`, `provenanceAnchorStatus`); see
  §1.6.2)
- `verdict-authority.json`: the same `verdictAuthority` record as a standalone
  file (projected verbatim from Core's validated result)
- `capsule-summary.json` (same capsule summary, also stored as a standalone
  file)
- `runtime-bootstrap.json` (`axiom.github.runtime-bootstrap.v1`): the adapter's
  manifest-driven provisioning summary (per-component `action`: `provisioned`,
  `present`, `skipped`, `blocked`; contract sha256; provisioned count; `lanes`
  array of the requested contract lanes)
- `replay-prerequisites.json` (`axiom.github.replay-prerequisites.v1`):
  whether the proposals selected a replay-stamping spec (`required`,
  `specIds`), the requested `lanes`, the `nim` toolchain record from Core
  preflight (`toolchain`), and the subject dependency-root assessment
  (`dependencyRoots`: `envVar=AXIOM_REPLAY_DEP_PATHS`, `source`
  `override`/`subject-lock`/`nimble-store`/`missing`/`not-required`, `status`,
  `detail`, `entries`; for `subject-lock` also `derivedFrom`
  `{path, commit, sha256}` and the staged `packages` `[{name, revision, url}]`)
- `diagnostics-summary.json`: adapter-side annotation emission summary (also
  embedded as `diagnostic.json.diagnostics`)
- `attestation-verified.json` (output of `gh attestation verify --format json`)
- `ax-version.txt`
- `ax_prove.log`
- `proposals.json` + `proposals.sha256`
- `ax_proof_state.json` when persisted
- in `ci-result` mode: `axiom.runtime-contract.json`,
  `runtime-preflight.json` (+ `.err`), `ci-result.json` (+ `.err` when present)
  when emitted
- in `ci-result` mode on `v0.8.0`+: `capsule-export.json` (+ `.err`) when the
  export was attempted, `capsule-verify.json` (+ `.err`) when verification ran,
  and the `capsule/` directory only when export and verification both PASS
  (`capsule-status=produced`)
- in `ci-result` mode on `v0.9.0`+ with `bundle-followup: true`:
  `bundle-summary.json`, `bundle-propositions.json`,
  `canonical-export.json` (+ `.err`), `canonical-export/vault/`,
  `cert-export-verification.json` (+ `.err`), `bundle-export.json` (+ `.err`),
  `bundle-verify.json` (+ `.err`) when the bundle chain ran, and the
  `evidence-bundle/` directory only when export and verify both PASS
  (`bundle-status=produced`)

This artifact is **diagnostic**, not an evidence/certificate product. Its
`diagnostic.json` is this repository's own schema; it is not a Core document.
`ci-result.json`, when validated, is Core's canonical document produced by
`ax report --ci-result`. `capsule-export.json` and `capsule-verify.json`, when
validated, are Core documents produced by `ax cert capsule-export` and
`ax cert capsule-verify`; `capsule/` is Core's emitted capsule directory. None
of them is a subject verdict.

### 1.6 Core CI contract mode (`ci-result`)

Activated only when the verified release manifest carries a 64-hex
`runtimeContractSha256`. The adapter then:

1. Requires `config/runtime/axiom.runtime-contract.json` in the bundle and
   verifies its SHA-256 equals `manifest.runtimeContractSha256`.
2. Selects the runtime lanes: `runtime-lane` input when set (`rust-lane`), else
   `rust-lane` when `subject-path` contains `Cargo.toml` (matching Core's
   `--project` dispatch), else no lane. Replay-stamping proposals add a lane
   too: the adapter resolves each proposition's `specId` against the verified
   bundle's `config/spec/**/*.json` catalog (no hardcoded spec id) and, when a
   selected spec declares a `replay` object, derives the contract lane that
   selects the `nim` component with the fewest additional CONDITIONAL
   components (`runtime_contract_lane_for_component`; `counterexample-replay`
   on v0.10.1) and appends it to the requested lanes. Runs manifest-driven
   runtime bootstrap (`scripts/lib/ci_runtime.sh`, `runtime_bootstrap`) after
   the contract digest is bound: reads `REQUIRED` components plus the
   `CONDITIONAL` components whose `requiredFor` includes any requested lane,
   derives download URLs from `officialSource` and pinned `sha256` assets (no
   adapter-side version table), provisions `z3` (temp extraction +
   `AXIOM_Z3_PATH`), `libpcre3` (only when absent; the pinned `.deb` is staged
   and copied into `/usr/lib/x86_64-linux-gnu` + `ldconfig`, which changes the
   host library directory and needs root or passwordless `sudo`), and checks
   `git` presence; unselected `CONDITIONAL` components are recorded as
   `skipped`. For `rust-lane` it provisions `charon` (supply-pin tarball,
   `charon` + `charon-driver`, identity check, `AXIOM_CHARON_BIN`), `rustup`
   (pinned `rustup-init`, isolated `RUSTUP_HOME`/`CARGO_HOME`, pinned nightly
   toolchain + `rustc-dev`/`llvm-tools`/`rust-src`), and `lean` (pinned elan
   installer, isolated `ELAN_HOME`, `leanprover/lean4:v<expectedVersion>`). For
   the replay lane it provisions `nim` (pinned archive, SHA-256 verified,
   extracted under the runtime dir, `bin/` prepended to `PATH`, `nim --version`
   must contain the contract `expectedVersion` 2.2.10). Fail-closed on unknown
   schema, unsupported platform, missing digest, download failure, digest
   mismatch, identity mismatch, or incomplete toolchain; writes
   `runtime-bootstrap.json` (`diagnostic.json.runtimeBootstrap`, including the
   selected `lane` and `lanes` array). The subject tree is never touched. It
   does not decide readiness.
3. Runs `AXIOM_ROOT=<bundle> ax version --preflight --json [--lane <lane>]...`
   and validates `axiom.runtime-preflight.v1`: schema id, `producer.name ==
   "ax"`, `producer.axiomVersion == <tag version>`, `contract.schemaVersion ==
   "axiom.runtime-contract.v1"`, `contract.axiomVersion`, `platform.id ==
   "linux-x86_64"`, `supportedPlatform == true`, `status == "READY"`,
   `ok == true`, empty `blockers`, and array `components`. With no lane the
   document must echo an empty `lanes` array; otherwise it must echo exactly
   the ordered requested lane list, every component selected by any requested
   lane must be `checked` and `OK`, and a `rust-lane` request additionally
   requires the `charon`/`rustup`/`lean` records present and OK. A replay-lane
   request therefore reports `nim` as checked/OK instead of `NOT_SELECTED`; a
   missing or wrong-version Nim fails closed with a named `nim` blocker. A
   non-zero preflight exit or any validation failure fails closed before
   `ax prove` (`exit-code` empty, `verdict=UNKNOWN`).
   After preflight, when a replay-stamping spec was selected, the adapter
   resolves the subject replay dependency roots in this order:
   - a non-empty `AXIOM_REPLAY_DEP_PATHS` override wins wholesale (normalized
     like Core; every entry must be an existing directory). An invalid override
     fails closed and is never replaced by a derived closure;
   - otherwise the closure is derived from the subject's own lock
     (`scripts/lib/ci_replay_closure.sh`): `nix/libp2p.lock` (Nimble lockfile
     schema version 2), else `nimble.lock` at the subject root, else
     `Cargo.lock`. Every Nim package is staged at its locked full 40-hex
     revision (`git init` + `fetch --depth=1 <rev>` + checkout, submodules
     honoured) and its HEAD is verified against the lock; the staged roots are
     re-asserted against the declared revisions immediately before prove. A
     lock entry that is not a full 40-hex commit, an unsupported
     `downloadMethod`, a malformed lock, a failed checkout, or a staged-HEAD
     drift fails closed and never builds a different closure. `*.nimble`
     requires are used only as a diagnostic fallback when no lock exists (they
     carry no pinned revisions and are never staged). A Cargo.lock closure is
     staged as well: git dependencies at their recorded full 40-hex revision
     (a short or missing rev fails closed) and registry crates via
     `cargo vendor --locked` into one shared vendor root (fail-closed when
     cargo or the subject Cargo.toml is absent);
   - otherwise a populated Nimble store under
     `$HOME/.nimble/{pkgs2,pkgcache,pkgs}` is used.
   A subject with no lock and no populated store fails closed before `ax prove`
   with an adapter error naming the missing prerequisite and
   `AXIOM_REPLAY_DEP_PATHS`, and writes `replay-prerequisites.json` (recording
   `source=subject-lock`, `derivedFrom.{path,commit,sha256}`, and the staged
   `packages` when the lock was used); the adapter never lets a replay that
   cannot execute degrade silently to `propositionVerdict=UNKNOWN`.
4. Runs
   `AXIOM_STATE_DIR=<state> AXIOM_SUBJECT_REPOSITORY=<slug> ax prove --proposals <copy> --project <subject> --subject-binding execution-bound --fresh`.
   Core measures the checkout identity (worktree root, clean tracked tree,
   HEAD commit, tree, normalized `origin` remote) and accepts a declared
   `subject.commit` that is exact or an ancestor of the measured HEAD.
   `AXIOM_SUBJECT_COMMIT` is intentionally not set: it requires exact equality
   with the declared claim and would reject the contract's ancestor case.
   Core refusals (e.g. `SUBJECT_MISMATCH`, dirty worktree, blob-pin mismatch)
   are exit 3 and are projected mechanically as `INVALID_INPUT` with no
   canonical CI result.
5. Only when `ax prove` exits 0 or 1 and proof state was persisted, runs
   `AXIOM_ROOT=<bundle> ax report --ci-result --state-file <state>
   --subject-root <subject>`. Consumes stdout only when exit is 0/1 and
   that `axiom.ci-result.v1` validation passes (see the bullet list below):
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
   - closed verdict vocabulary (`PASS`/`FAIL`/`BLOCKED`/`INCONCLUSIVE`) with
     closed verdict->`basis` coupling: `PASS` accepts `PROVEN`/`REUSED`/
     `NO_OBLIGATION`, `FAIL` accepts `DISPROVED`/`SPEC_INJECTION`/`NONE`
     (`DISPROVED` is the v0.10.2+ replay-confirmed proof-level `FAIL` basis;
     `SPEC_INJECTION` is the v0.10.3+ fail-closed `FAIL` basis when a
     differential control carrier was SAT — the indictment is the spec
     injection, not the subject; `NONE` is `FAIL` without established disproof
     evidence), and `BLOCKED`/`INCONCLUSIVE` accept only `NONE`;
   - from v0.10.4 (#1778) the required `runOutcome.evidenceClass` field is
     checked against its closed vocabulary (`none`, `fresh-verification`,
     `replay-confirmed`, `solver-model`, `solver-proof`, `mixed`) and must be
     coherent with the verdict/basis pair: `FAIL`/`DISPROVED` names an
     establishing class (`replay-confirmed`, `solver-model`, or `mixed`),
     `PASS`/`PROVEN` names a proof class (`fresh-verification`, `solver-proof`,
     or `mixed`), and every other verdict/basis carries `none`. Documents
     from releases before v0.10.4 omit the field and stay valid for their own
     release version;
   - `gateVerdict` consistent with verdict, boolean completeness fields, array
     `reuseConditions`, object `executionIdentity`,
     `exit.exitCode` 0/1 consistent with verdict, and `exit.axis` consistent
     with `exitCode`;
   - `ax report --ci-result` exit equals `ax prove` exit; exit 0 implies
     verdict `PASS`, exit 1 implies verdict != `PASS`.
   Then `verdict` is `runOutcome.verdict` verbatim and `ci-result-path` points
   to the document. Any validation or consistency failure removes the document
   and fails closed (`verdict=UNKNOWN`, `ci-result-path` empty, non-zero adapter
   exit). A `runOutcome.verdict`/`basis` vocabulary or coupling violation is
   reported with a named reason (`RUN_OUTCOME_VERDICT_UNKNOWN`,
   `RUN_OUTCOME_BASIS_UNKNOWN`, or `RUN_OUTCOME_VERDICT_BASIS_MISMATCH`), and an
   `evidenceClass` violation is reported as `RUN_OUTCOME_EVIDENCE_CLASS_MISSING`,
   `RUN_OUTCOME_EVIDENCE_CLASS_UNKNOWN`, or
   `RUN_OUTCOME_EVIDENCE_CLASS_MISMATCH`; the accepted vocabularies are
   drift-guarded against Core's `RunVerdictBasis` and `EvidenceClass` enums.

If `ax prove` exits 2, 3, or 4 in `ci-result` mode, `ax report --ci-result` is
not invoked and the mechanical exit projection applies (`INTERNAL_ERROR`,
`INVALID_INPUT`, `NOT_CURRENT`). Unknown optional fields in the document are
ignored by the jq validation; required fields and closed vocabularies are
checked.

### 1.6.1 Optional Core diagnostics → GitHub annotations (P6, v0.7.3+)

`v0.7.3` adds the optional top-level `diagnostics` block
(`axiom.ci-diagnostics.v1`, Core contract §3.8) to `axiom.ci-result.v1`. The
block is additive and non-authority; a state with no governed unit omits it
and produces the unchanged v0.7.2 document shape. The adapter consumes it only
when `ci-result` validation succeeded and the block is present:

1. Validates the block with `scripts/lib/ci_diagnostics.sh`
   (`ci_diagnostics_validate`): schema id, closed `code`/`severity` pairing
   (`unit.disproved`/`error`, `unit.unresolved`/`warning`,
   `unit.verified`/`info`), non-empty `message`, `location` either `null` or an
   object with exactly `{file, line, endLine, symbol, blobSha256}`, safe
   workspace-relative `file` (no leading `/`, no `\`, no empty/`.`/`..`
   segment, no control characters), `1 <= line <= endLine`, 64-hex
   `blobSha256`; `totalCount >= 0`, `truncated == (totalCount > 100)`, at most
   100 items, items sorted ascending and unique by `unit`.
2. Renders each item as a GitHub workflow annotation with the Core `severity`
   mapped 1:1 (`error` → `::error`, `warning` → `::warning`, `info` →
   `::notice`; never promoted). Resolved locations become
   `file=,line=,endLine=,title=` properties; `location: null` items become
   title-only annotations. Message/property escaping follows the Actions
   toolkit (`%` → `%25`, CR → `%0D`, LF → `%0A`; properties also `:` → `%3A`,
   `,` → `%2C`).
3. Caps each severity type at 10 annotations (the Actions runner keeps at most
   10 issues per type per step) and counts the rest as omitted; the totals are
   recorded in `diagnostic.json` and the two `diagnostics-*-count` outputs.
4. A block that fails validation is **ignored**: no annotation is emitted, the
   step prints a warning, `diagnostic.json` records `diagnostics.valid=false`,
   and `verdict`/`exit-code` stay exactly what Core returned (never promoted,
   never altered). A missing block yields `diagnostics.present=false`.

Annotation commands are non-authority: in the Actions runner
(`IssueCommandExtension`) they call `AddIssue` and never change the step or
job outcome, which is decided by the process exit code, and the adapter's
`verdict` remains Core's `runOutcome.verdict`. Annotations (and the diagnostics
block itself) are not proof of correctness; they are Core-reported diagnostic
pointers only.

### 1.6.2 Optional Core evidence capsule follow-up (P4 A2, v0.8.0+)

`v0.8.0` adds two separate evidence-capsule CLI surfaces (Core contract
`docs/spec/evidence_capsule_contract.md` §3.4/§4.4):
`ax cert capsule-export --state-file <state> --out <dir> [--proposals <path>]
[--json]` (`axiom.cert-capsule-export.v1`, exit 0 emitted / 1 refusal / 2
usage) and `ax cert capsule-verify --capsule <dir> --json`
(`axiom.cert-capsule-verify.v1`, exit 0 PASS / 1 FAIL / 2 usage). `ax prove
--capsule-out` is removed in v0.8.0 (unknown option, exit 3). The adapter
consumes these surfaces as a non-authority follow-up after an in-contract prove
run:

1. Opt-in: the follow-up runs only when the `capsule-followup` Action input is
   `true` (or `1`); the default is `false` (off). It is attempted only when
   opted in, the verified manifest version is `X.Y.Z` >= `0.8.0`, `ax prove`
   exited 0 or 1, a proof state was persisted, and the run accounting is not
   broken. Otherwise `capsule-status` is `not-attempted` (or `unsupported`
   before v0.8.0) and no capsule command is invoked. `capsule-summary.json`
   records `optIn` (`true`/`false`).
2. `AXIOM_ROOT=<bundle> AXIOM_STATE_DIR=<state> ax cert capsule-export
   --state-file <state-file> --out <diagnostic>/capsule --json` is run. The
   export re-executes the recorded replay harness once under the caller's
   environment (the Action provisions contract-pinned Nim when a
   replay-stamping spec is selected, and exports the subject-lock derived
   dependency roots as `AXIOM_REPLAY_DEP_PATHS` when it staged them; an
   explicit caller override is inherited unchanged) and is never
   part of the prove run; its exit never touches the prove exit or
   `runOutcome`. stdout is accepted only
   when it validates as `axiom.cert-capsule-export.v1` (`schema`, `verdict`
   `PASS|FAIL`, string `detail` empty on PASS / non-empty on FAIL, non-empty
   `out`). A refusal or malformed document yields `capsule-status=not-produced`
   with the detail recorded verbatim; the capsule directory is removed.
3. Only when export returned PASS (exit 0, valid document, directory created)
   is `AXIOM_ROOT=<bundle> ax cert capsule-verify --capsule <diagnostic>/capsule
   --json` run (fresh-process structural verification + consumer
   recomputation). stdout is accepted only when it validates as
   `axiom.cert-capsule-verify.v1`: closed schema id, `verdict`/`capsuleIntegrity`
   `PASS|FAIL`, string `detail`, array `claimAssessments` of closed-shape claim
   assessments, `claimStatus` `PASS|FAIL|UNKNOWN`, `assessmentCompleteness`
   `COMPLETE|INCOMPLETE`, `provenanceAnchorStatus` `PASS|FAIL|UNKNOWN`; with
   Core's fail-closed couplings: PASS iff COMPLETE, PASS requires
   `capsuleIntegrity == PASS` and empty detail, FAIL requires non-empty detail,
   no `claimStatus`/claim `status` `PASS` while provenance is `UNKNOWN`, and a
   COMPLETE document carries exactly one assessment whose status/provenance are
   reflected verbatim. Failure produces `capsule-status=not-produced` and
   removes the capsule directory.
4. When both PASS, `capsule-status=produced`, `capsule-path=capsule`, and the
   capsule directory is retained in the diagnostic artifact. The outputs
   `capsule-verdict` (`verdict`), `capsule-integrity` (`capsuleIntegrity`),
   `capsule-claim-status` (`claimStatus`), `capsule-assessment-completeness`
   (`assessmentCompleteness`), `capsule-claim-assessments` (`claimAssessments`,
   compact JSON), and `capsule-provenance-status` (`provenanceAnchorStatus`)
   expose Core's validated fields verbatim. All of them are empty whenever
   `capsule-status` is not `produced` (including when a verify FAIL document
   arrives on a nonzero verify exit).

Non-authority: neither an export verdict nor a verify verdict can change the
Action's `verdict`, `exit-code`, or step/job outcome. The capsule-verify
`verdict` verifies the capsule directory and consumer recomputation; it is not
a subject verdict and is never mapped into `runOutcome.verdict`. On the offline
path `provenanceAuthenticity`/`provenanceAnchorStatus` stay `UNKNOWN`
(`anchor-missing`) and `claimStatus` stays `UNKNOWN`; the adapter never promotes
them.

### 1.6.3 Optional Core Evidence Bundle v2 follow-up (P4 B3, v0.9.0+)

`v0.9.0` ships the standalone `evidence-verify` binary in the release bundle
(root `evidence-verify`, digest-bound by `manifest.evidenceVerifierSha256` and
optional `manifest.verifierBuildId`) and lands Core's canonical admission
export transition; official `v0.9.1` adds the six policy digest inputs that
`evidence-verify export` hashes into `manifest.policy.policyDigest`
(`config/decision_binding.waiver.json`, `config/policy/epoch_manifest.json`,
`config/policy/landing_required_gateway_tests.json`,
`config/policy/merge_admission.json`, `config/trusted_checker_closure.json`,
`config/trusted_writer_set.json`). (`evidence-verify export --canonical-export <dir>` consumes
the `ax cert export` set; `evidence-verify verify` gains required-leg
enforcement). The adapter consumes this surface as an opt-in, non-authority
follow-up after an in-contract prove run:

1. Opt-in and gating: the follow-up runs only when the `bundle-followup` Action
   input is `true` (or `1`); the default is `false`. It is attempted only when
   opted in, the verified manifest version is `X.Y.Z` >= `0.9.0` and carries a
   64-hex `evidenceVerifierSha256`, `ax prove` exited 0 or 1, a proof state was
   persisted, and the run accounting is not broken. Otherwise `bundle-status`
   is `unsupported` (before v0.9.0 / no digest), `not-attempted` (opt-in off,
   not in-contract, broken accounting), and no bundle command is invoked. On a
   release that declares `evidenceVerifierSha256`, the extracted
   `evidence-verify` binary must exist, be executable, and match the manifest
   digest (fail-closed, before any `ax prove` run).
2. Canonical admission export: the adapter builds the run-scoped scope from
   the proof state's sealed `unitEvidenceRefs[].canonicalEvidence` rows (the
   `propositionHash` -> `canonicalProposition` map and the unit keys as
   `--target` values) and runs
   `AXIOM_ROOT=<bundle> ax cert export --vault <state>/build/certificates --out
   <diagnostic>/canonical-export --target <unit> ... --json` followed by
   `ax cert verify-export --bundle <diagnostic>/canonical-export/vault --target
   <unit> ... --json`. Both stdout documents are validated against
   `axiom.cert-export.v1` and `axiom.cert-verify-export.v1`; a refusal or a
   non-PASS verdict stops the chain (`bundle-status=not-produced`).
3. Evidence Bundle v2 export/verify: the adapter runs
   `evidence-verify export <state> <repository> <commit> <base> <subject-dir>
   <diagnostic>/evidence-bundle --canonical-export <diagnostic>/canonical-export
   --propositions <map> --head-sha <commit> [--run-id <id>] [--run-attempt <n>]
   [--event <name>] [--workflow-path <path> --workflow-ref <ref>]` and then
   `evidence-verify verify <diagnostic>/evidence-bundle --profile core --json`.
   The verify outcome is validated as `axiom.evidence-bundle.verify.v1`: six
   named legs with closed statuses, `requiredLegs` subset, 64-hex digests, and
   Core's fail-closed coupling (`exitCode 0` requires every required leg to be
   `PASS`; `exitCode 1` requires at least one required leg to be non-`PASS`).
   `evidence-verify verify --profile core --json` defaults to bundle-only legs
   (`bundleContent`, `certEvidence`, `subjectBinding`); optional legs (`kernel`,
   `provenance`, `mergeAuthority`) stay `NOT_CHECKED` and are never promoted by
   the adapter.
4. When the verify exit code is 0 and the outcome validates,
   `bundle-status=produced`, `bundle-path=evidence-bundle`, and the bundle
   directory is retained in the diagnostic artifact. `bundle-verify-exit`,
   `bundle-evidence-digest`, `bundle-provenance-digest`, `bundle-digest`,
   `bundle-cert-count`, and `bundle-required-legs` expose Core's validated
   fields verbatim. All of them are empty whenever `bundle-status` is not
   `produced`; the `evidence-bundle/` directory is removed on any failure.

Non-authority: an export outcome or a bundle verify exit never changes the
Action's `verdict`, `exit-code`, or step/job outcome. The bundle verify
outcome verifies a bundle directory (bundle self-consistency and certificate
identity recomputation); it is not a subject verdict and is never mapped into
`runOutcome.verdict`. The adapter does not re-derive any certificate field,
leg status, or digest.

**Official v0.8.0 bundle limitation (observed, not papered over; repaired in
v0.8.1).** The official v0.8.0 bundle carries `.axiom_root`, `config/spec/`,
`config/runtime/`, `data/verification_scope.lock`, `data/baseline.json`, and
`data/bug_attribution/`, but it does not carry
`config/policy/merge_admission.json`, which v0.8.0 `capsule-export` requires
for `policyScope` (contract D5). On the official v0.8.0 bundle, export
therefore fails closed with `policy file unreadable
(config/policy/merge_admission.json)` (`axiom.cert-capsule-export.v1` verdict
`FAIL`, exit 1). Official v0.8.1+ bundles carry that policy file unmodified
(Core productization contract §1b amendment), so the policy requirement is met
from the release assets alone. On a hosted runner the adapter derives the
subject's replay dependency closure from the subject lock for replay-stamping
specs (contract-pinned Nim + staged locked packages; fails closed before prove
when no lock, override, or populated Nimble store exists).
The `smoke` and `pinned-consumer` CI fixtures have no replay-confirmed
disproof: with opt-in `true` their assertions expect
`capsule-status=not-produced` with Core's refusal recorded verbatim and
unchanged verdict/exit. The `real-subject` job's replay-confirmed `DISPROVED`
run derives the closure from the subject's own `nix/libp2p.lock`
(`dependencyRoots.source=subject-lock`), so it expects
`capsule-status=produced` (export and structural verify
`PASS`; `claimStatus` and `provenanceAnchorStatus` stay `UNKNOWN` on the
offline path and are never promoted).

**Core overlay blob pins (v0.7.2 behavior, confirmed by Core).** Before
dispatch, Core verifies the blob pin of every presence-optional overlay whose
governed module exists in the subject tree (`verifySubjectBlobPin` via
`prepRegistryFlippedLanes`), independently of the requested `specId`/`target`:
module absent → inert; module present with different bytes → `blob mismatch …
fail-closed`, exit 3 for the whole run. v0.7.2 added the ticket-wait overlay
(`nim_libp2p_ticket_wait_truncation.json`, pinned to
`Archright/nim-libp2p@583f2c2e0bb005a82af40eed73d1dbb6ea798227`,
`libp2p/protocols/kademlia/protobuf.nim` blob `7c1b8843…`). A full checkout of
`iftech/nim-libp2p@d9e8769c…` contains that path with different bytes
(`5502a635…`), so it is refused in v0.7.2 (both `execution-bound` and
`static`); the adapter reports `INVALID_INPUT` with no canonical CI result.
The adapter's `real-subject` CI job therefore uses the overlay's own pinned
public commit `iftech/nim-libp2p@583f2c2e…` with `SPEC-LIBP2P-TICKET-WAIT`
(exit 1, `runOutcome.verdict=FAIL`, `gateVerdict=FAIL`, CAPABLE,
`attempted=true`, unit `SPEC-LIBP2P-TICKET-WAIT` — the truncation defect
reproduced). The job asserts the expected proposition verdict `DISPROVED`
(`display.propositions[].verification.verdict` and
`display.units[].propositionVerdict`), not just `attempted=true`, so a
regression to `UNKNOWN` fails the job loudly. The `real-subject` job passes
only the documented Action inputs; it has no workflow-local pin list and sets
no `AXIOM_REPLAY_DEP_PATHS` override. The Action derives the closure from the
subject's own `nix/libp2p.lock` and stages it at the locked revisions, so its
replay-confirmed `DISPROVED` run records `dependencyRoots.source=subject-lock`
with `derivedFrom.path=nix/libp2p.lock` at the subject commit and expects
`capsule-status=produced` (export and structural verify `PASS`;
`claimStatus` and `provenanceAnchorStatus` stay `UNKNOWN` on the offline path
and are never promoted). A minimal SHA-1 fixture that does not contain
`protobuf.nim` stays inert for ticket-wait and passes.

### 1.6.4 Verification authority record and binding (issue #29)

Core's `runOutcome.verdict` stays the sole machine verdict, but the adapter
makes the **authority** behind that verdict explicit and fail-closed so a
`PASS/PROVEN` can never be presented as if an unattempted or malformed
proposition drove it. On every completed run the adapter writes a
`verdictAuthority` record (`schemaVersion: axiom.github.verdict-authority.v1`)
into `diagnostic.json` and `verdict-authority.json`:

| Field | Contract |
|---|---|
| `valid` | `true` for a record whose binding held; set to `false` (with `rejectedReason`) on the standalone `verdict-authority.json` and the `diagnostic.json.verdictAuthority` copy when the binding failed closed. A record that is not `valid == true` or carries a `rejectedReason` can never validate. |
| `kind` | `scope-lock` (Rust lane with a workspace `scope-lock-path`), `propositions` (every other lane), or `undeclared` (Rust lane without a workspace scope lock). |
| `proposalsRole` | `advisory` for `scope-lock`/`undeclared`; `authority` for `propositions`. |
| `scopeLock` | `{source, sha256}` of the seeded lock (`workspace` or `bundle`) as recorded by the adapter. Under `scope-lock` this must equal the seeded lock bytes (`data/verification_scope.lock`). |
| `propositions` | `{source: "axiom.ci-result.v1 display.propositions[]", available, entries}`. `entries[]` is projected verbatim from Core's validated display rollup (`id`, `capabilityStatus`, `capabilityReason`, `attempted`, `verdict`); `available` is `false` without a canonical CI result. |

**Authority selection (Core v0.10.1+).**

- **Rust lane + workspace scope lock → `scope-lock`.** `ax prove --project`
  verifies the `rust_targets` declared by the seeded scope lock (resolved with
  `axiom.specs.json` / the subject spec). Claim-form propositions
  (`logic: "axiom-ir-v1"`, `"axiom-claim-ir-v1"`, `"axiom-claim-ir-v2"`) are
  capability-only intake facts in Core
  (`docs/spec/byo_agent_proposition_contract.md` §14): they install no overlay,
  run no claim-form verification lane, and cannot yield `PROVED`/`DISPROVED`.
  A schema-valid claim-form proposition therefore reports
  `INCAPABLE{CLAIM_LANE_NOT_EQUIPPED}`, `attempted=false`, `verdict=null` by
  design — never `MALFORMED_CLAIM_IR`. The proposals document is still
  subject-bound (execution-bound) and its single target is projected onto
  `--target`, but it is **advisory** to the verdict and never a verdict input.
  `axiom-claim-ir-v2` would run Core's claim lane, but that lane is not the
  scope-lock proof; this adapter deliberately does not select it as the
  Rust-lane authority. The verified unit (`subset_crate::checked_add_u8`) is
  bound to the scope lock's `rust_targets`, not to the proposition.
- **Other lanes → `propositions`.** The proposals document drives Core's run
  outcome. A `PASS` requires every proposition `CAPABLE`, attempted
  (`verification.attempted == true`), `verification.verdict == "NOT_DISPROVED"`,
  and its target bound to a display unit target; a non-`PASS` run may honestly
  carry `INCAPABLE` propositions because it claims no pass.
- **Rust lane without a workspace scope lock → `undeclared`.** The bundle's
  topic-neutral lock declares no subject target manifest; proposals stay
  advisory and `verdict_authority_validate` has no `undeclared` mode, so any
  canonical result under `undeclared` authority is refused fail-closed (the
  operator must supply `scope-lock-path`). **Breaking change for existing
  Rust-lane callers:** before this contract a `runtime-lane: rust-lane` run
  without `scope-lock-path` returned `PASS` against the bundle lock; it now
  fails closed with `verdict=UNKNOWN` and no canonical result. The only
  remediation is supplying `scope-lock-path` — omitting `runtime-lane` does
  **not** avoid the Rust lane, because a subject checkout containing
  `Cargo.toml` auto-selects `rust-lane` (matching Core's `--project`
  dispatch).

**Fail-closed binding (post-write check).** After writing `diagnostic.json`
and when a canonical `axiom.ci-result.v1` result is valid, the adapter runs
`verdict_authority_validate` (`scripts/lib/ci_authority.sh`):

- `scope-lock` requires: `diagnostic.runtimeLane == "rust-lane"`;
  `diagnostic.verdictAuthority` schema/kind/role as above; `scopeLock.source ==
  "workspace"` and the seeded scope-lock bytes sha256 equal both
  `diagnostic.scopeLock.sha256` and `verdictAuthority.scopeLock.sha256`;
  `diagnostic.proposals.sha256` and `subject.proposals.documentSha256` equal
  the proposals bytes; `subject.proposals.overlaySpecRelPaths == []`;
  `subjectStatus.matchesCurrent == true`; the lock declares a non-empty
  `rust_targets` manifest; every `display.units[].targetSymbol` and every
  proposition target is declared by the lock; every `display.propositions[]`
  entry is `INCAPABLE` with a non-empty reason that is not
  `MALFORMED_CLAIM_IR`, `attempted == false`, `verdict == null`; proposition
  ids/count match the proposals document and `propositions.entries` equals
  the CI display rollup verbatim; `display.schemaVersion ==
  "rust-lane-display-v1"` with a non-empty unit array in the closed status set;
  and under verdict `PASS`, `runOutcome.basis == "PROVEN"` and every unit is
  `verified`.
- `propositions` requires: diagnostic kind/role as above;
  `runtimeLane != "rust-lane"`; `propositions.entries` equals the CI display
  rollup verbatim; proposals digest binds both the result and the diagnostic;
  display proposition ids match both the proposals document and
  `subject.proposals` (with matching `propositionCount`); and under verdict
  `PASS`, a non-empty `display.units`, every proposition `CAPABLE`, attempted,
  `NOT_DISPROVED`, and every proposition target present in
  `display.units[].targetSymbol`.
- Any disagreement **fails closed**: the canonical `ci-result.json` is moved to
  `ci-result.rejected.json`, both `verdict-authority.json` and
  `diagnostic.json.verdictAuthority` are marked `valid=false` with the same
  `rejectedReason`, `diagnostic.result.verdict` becomes `UNKNOWN`,
  `result.canonicalCiResultValid=false`,
  `result.verdictAuthorityBinding={valid:false,detail}`, `ci-result-path` is
  empty, `adapter-error.txt` is written, and the adapter exits 1. A `PASS` is
  never surfaced over an unattempted, `INCAPABLE`-on-proposition-authority, or
  malformed proposition. A Rust-lane `PASS` without a canonical CI result
  (legacy mode) is likewise refused.

No Core change is required: Core v0.10.1 already projects the capability facts
and verifies the scope lock's `rust_targets`; canonicalizing the fixture
expression (`BIN(boEq,V(n:BV64),L(5))`, never bare `"true"`) was already merged
in PR #32. The CI `rust-lane` job asserts the authority record, the scope-lock
binding, the advisory capability facts (`CLAIM_LANE_NOT_EQUIPPED`,
`attempted=false`, never `MALFORMED_CLAIM_IR`), and the absence of overlays.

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
  - Report can additionally demote a previously `PASS` outcome to
    `INCONCLUSIVE` when `repoRoot` subject binding does not match the proof
    run subject (Core main/v0.7.2). The adapter consumes `ax report --ci-result`
    instead (§1.6), never `ax report --json`.
- ~~No GitHub Check annotations / file:line annotations~~ — **superseded in
  v0.7.3** for the optional `diagnostics` block (§1.6.1). Until v0.7.2 the
  canonical report and `display.units[]`/`display.propositions[]` carried no
  stable file/line fields, and overlay specs / proposition `source_location`
  remain intake metadata, never an annotation contract. With v0.7.3, Core may
  resolve a unit location from the measured checkout bytes (bound to the
  recorded module blob digest) and the adapter renders those Core-resolved
  locations as non-authority GitHub workflow annotations. The adapter never
  resolves, guesses, or re-derives a location, and does not call the Checks
  API.
- ~~No Evidence Bundle v2 / `evidence-verify` / portable certificate~~ —
  **superseded in v0.9.0/v0.9.1** for the standalone evidence verifier distribution
  (§1.6.3). v0.8.0 shipped the evidence-capsule CLI surfaces
  (`ax cert capsule-export`, `ax cert capsule-verify --json`,
  `axiom.cert-capsule-verify.v1`) for one `replay_observation` claim on the
  replay-confirmed disproof path (§1.6.2). v0.9.0 ships the standalone
  `evidence-verify` binary in the bundle and the canonical export
  consumption/required-leg surfaces; the adapter consumes them as an opt-in,
  non-authority follow-up. No capsule output and no bundle output is a subject
  verdict.
- No VKD claim about the subject.
- No subject replay dependency resolution for subjects without a declared
  closure, and no capsule/kernel toolchain provisioning: the Action derives
  and stages a replay closure only from the subject's own lock (`nix/*.lock`,
  `nimble.lock` or `Cargo.lock`; an explicit `AXIOM_REPLAY_DEP_PATHS` override
  wins wholesale) and never guesses "latest" or installs a different closure;
  `capsule-export`
  re-executes the recorded replay harness and fails closed when the caller
  environment lacks the roots it needs (§1.6.2). The manifest-driven runtime
  bootstrap provisions the `REQUIRED`
  components of the verified Core runtime contract (`z3`, `libpcre3` when
  absent, `git` presence), that lane's `charon`, `rustup`, and `lean`
  components when `rust-lane` is selected, and the contract-pinned `nim`
  component when a replay-stamping spec selects the replay lane. Unselected
  CONDITIONAL components and the Lean kernel/replay lanes are recorded as
  `skipped` and never installed; subject replay dependency roots are resolved
  fail-closed before prove (lock derivation, override, or populated Nimble
  store).
- No `evidence-verify --kernel` / full-profile verification from the Action:
  the bundle follow-up uses `--profile core` (bundle-only legs). Kernel
  re-execution (`--kernel`) requires the pinned Lean/Z3 toolchain and the
  same verifier build; provenance and merge-authority legs require external
  GitHub observations not supplied by the adapter. The adapter never promotes
  `NOT_CHECKED` optional legs.
- No Lean/Z3 toolchain provisioning for bundle export: `evidence-verify export`
  measures the live toolchain (`proofs/lean-toolchain`, `lean --version`, and
  the pinned Z3 binary against `data/policy/z3_binary_checksums.json`) and
  fails closed without it (`bundle-status=not-produced`, Core's detail
  recorded verbatim).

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
- Runtime: `libpcre3` and (for `ci-result` releases) the manifest-pinned `z3`
  are provisioned by the adapter from the verified Core runtime contract
  (`z3` extracted into `$RUNNER_TEMP` with `AXIOM_Z3_PATH`; `libpcre3` copied
  into `/usr/lib/x86_64-linux-gnu` when absent, requiring root or passwordless
  `sudo`). Hosted `ubuntu-24.04` images lack `libpcre3` by default; the
  adapter's libpcre3 materialization changes the host library directory and
  fails closed without privilege. For `rust-lane` (Cargo subjects or explicit
  `runtime-lane: rust-lane`) the adapter also provisions the contract-pinned
  `charon`, `rustup` (pinned nightly toolchain + `rustc-dev`/`llvm-tools`/
  `rust-src`), and `lean` (Lean 4.33.0) components into isolated
  `$RUNNER_TEMP` homes. When a proposal selects a verified-bundle spec that
  stamps a replay harness, the adapter also selects the contract lane for
  `nim` and provisions the pinned Nim 2.2.10 archive into
  `$RUNNER_TEMP/axiom-integration/runtime` (SHA-256 verified, version probed,
  `bin/` on `PATH`). Subject replay dependency roots are resolved before prove
  from an explicit `AXIOM_REPLAY_DEP_PATHS` override, else the subject's own
  lock (`nix/libp2p.lock` / `nimble.lock` / `Cargo.lock`, packages staged at
  locked 40-hex revisions and verified), else a populated Nimble store under
  `$HOME/.nimble`; resolution and staged-root verification are fail-closed. For
  other prove lanes (Lean kernel) the Core-documented toolchain remains a
  runner prerequisite, not provisioned by the Action. On `ci-result` releases,
  `ax version --preflight --json [--lane <lane>]...` is the authority: it
  evaluates Core's runtime contract manifest and must report `READY` for
  `linux-x86_64` (REQUIRED: `z3` 4.13.3, `git`, `libpcre3`; `rust-lane`:
  `charon`, `rustup`, `lean`; replay lane: `nim`; other CONDITIONAL components
  are not selected by the adapter; `jq` is `NOT_REQUIRED`).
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
| P1 | Official execution-bound subject binding | **Released in v0.7.2** (`ax prove --subject-binding execution-bound`: measured checkout identity, exact/ancestor claim relation, fail-closed `SUBJECT_MISMATCH`/`SUBJECT_BINDING_*`); consumed by this adapter in `ci-result` mode. v0.7.1 still rejects `--subject-binding` (unknown option, exit 3). |
| P2 | Canonical external-subject CI result | **Released in v0.7.2** (`ax report --ci-result`, `axiom.ci-result.v1`, closed option set, exit 3 lookup failures, exit 0/1 result documents); consumed verbatim by this adapter in `ci-result` mode. v0.7.1 has no `--ci-result`. |
| P3 | Official runtime contract and preflight | **Released in v0.7.2** (`axiom.runtime-contract.v1`, `ax version --preflight [--json]`, bundle `config/runtime/axiom.runtime-contract.json` digest-bound by `manifest.runtimeContractSha256`); consumed by this adapter in `ci-result` mode. v0.7.1 ignores `--preflight` (legacy `ax version` output), so the adapter gates the new mode on the manifest field, not on the flag. |
| P4 | Evidence Bundle v2 / replay distribution | **A1 released in v0.8.0; B2 released in v0.9.0**: `ax cert capsule-export` / `ax cert capsule-verify --json` (`axiom.cert-capsule-verify.v1`) ship in official `v0.8.0` for one `replay_observation` claim and are consumed as an opt-in non-authority follow-up (§1.6.2). Official `v0.9.0` ships the standalone `evidence-verify` binary in the bundle (`manifest.evidenceVerifierSha256`, optional `verifierBuildId`), canonical export consumption (`--canonical-export`), and required-leg profiles; official `v0.9.1` carries the six policy digest inputs `evidence-verify export` hashes (v0.9.0 carried only `config/policy/merge_admission.json`, so export failed closed on the immutable assets); consumed as an opt-in non-authority follow-up (§1.6.3). The official v0.8.0 bundle does not carry the policy bytes `capsule-export` requires (repaired in v0.8.1). |
| P5 | Public stable JSON schema / minimum fields | **Released in v0.7.2**: `docs/spec/ci_result_contract.md`, `docs/spec/schemas/axiom.ci-result.v1.schema.json`, contract tests. |
| P6 | Source location / annotation fields | **Released in v0.7.3**: optional additive `diagnostics` block (`axiom.ci-diagnostics.v1`, Core contract §3.8) with Core-resolved unit locations bound to the measured module blob digest; rendered by this adapter as non-authority GitHub workflow annotations (§1.6.1). v0.7.2 and earlier omit the block. |

P1/P2/P3/P5 are satisfied by the official `v0.7.2` release; `v0.7.3` adds the
optional P6 diagnostics surface; `v0.8.0` adds the P4 A2 evidence-capsule CLI
surfaces (`ax cert capsule-export` / `ax cert capsule-verify --json`), consumed
as a non-authority follow-up; `v0.9.0` adds P4 B2/B3: the standalone
`evidence-verify` binary in the official bundle and the canonical-export
Evidence Bundle v2 chain, consumed as an opt-in non-authority follow-up. The
adapter's CI (`smoke`, `real-subject`, `pinned-consumer`) pins the current
official release and exercises the `ci-result` path end to end (verified
locally against the real release assets: `INCONCLUSIVE` on the SHA-1 smoke
fixture and `FAIL` on the public `iftech/nim-libp2p@583f2c2e…` ticket-wait
subject); the capsule and bundle follow-ups are asserted to record their honest
outcomes without changing verdict or exit.
Note that a subject tree containing a module governed by a presence-optional
Core overlay with a different blob pin is refused by Core (exit 3) before
verification; the adapter surfaces that as `INVALID_INPUT` with no CI result.

## 6. Compatibility changes

Any change to the Action interface, output semantics, or verified release layout
requires:

1. Updating this contract and `docs/architecture.md`.
2. Verification against an actual official release artifact.
3. A new ADR if an alternative integration mechanism is introduced.
