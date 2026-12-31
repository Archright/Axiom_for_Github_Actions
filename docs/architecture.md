# Architecture

## 1. Purpose

`Archright/Axiom_for_Github_Actions` is a **Platform Integration Adapter** for
Axiom. Its job is to carry Axiom's verification result onto GitHub without
owning, re-deriving, or weakening any verification authority.

Axiom Core (`Archright/Axiom`) is the **Engine Adapter** and the sole owner of
verification semantics, CLI exit states, run outcomes, evidence, and reports.
Core's own repository policy (`docs/agents/operations.md`) places all engine
adapters, parsers, and gateways in Core and permits platform integration
adapters such as this repository to consume an already-defined Core execution
contract and project its results onto external platforms.

## 2. System boundary

```
┌──────────────────────────────┐        ┌────────────────────────────────────┐
│  Caller GitHub workflow      │        │  Archright/Axiom (Core)            │
│  (subject repository)        │        │  official release vX.Y.Z           │
│                              │        │  - tarball + attestation           │
│  checkout (HEAD = subject)   │        │  - manifest.json + SHA256SUMS      │
│  proposals.json (schema v2)  │        │  - bundled ax binary               │
│                              │        │  - runtime contract (new releases) │
└──────────────┬───────────────┘        └─────────────────┬──────────────────┘
               │ uses: Archright/Axiom_for_Github_Actions@<pinned>
               ▼                                          │
┌──────────────────────────────────────────────────────┐  │
│  Composite Action (this repository)                  │  │
│  - download pinned release assets                    │  │
│  - verify tarball attestation (trust root)           │  │
│  - bind manifest + extracted ax to that root         │  │
│  - legacy release (no runtimeContractSha256):        │  │
│      run `ax prove --proposals ... --project ...`    │  │
│      project exit state                              │  │
│  - CI-contract release (runtimeContractSha256 set):  │  │
│      verify runtime contract; preflight READY;       │  │
│      `ax prove --subject-binding execution-bound`;   │  │
│      `ax report --ci-result`; validate document;     │◄─┘
│      consume runOutcome.verdict verbatim;            │  │
│      optional v0.8.0+ capsule-export/-verify (non-   │  │
│      authority)                                      │◄─┘
│      optional v0.9.0+ (full chain v0.9.1+) export ->  │  │
│      bundle -> evidence-verify verify (non-auth.)    │◄─┘
│  - persist diagnostic bundle                         │
└──────────────┬───────────────────────────────────────┘
               │
               ▼
┌──────────────────────────────────────────────────────┐
│  GitHub surfaces                                     │
│  - job check (native Actions job status)             │
│  - GITHUB_STEP_SUMMARY                               │
│  - Axiom CI Diagnostic Artifact (actions/upload-artifact) │
└──────────────────────────────────────────────────────┘
```

### Responsibility split

| Concern | Owner |
|---|---|
| Verification semantics, proofs, verdicts, evidence | Axiom Core |
| CLI exit state (0/1/2/3/4) and `runOutcome.verdict` | Axiom Core |
| VKD and canonical report documents | Axiom Core |
| Release assembly, provenance attestation, manifest | Axiom Core release pipeline |
| Pinning, downloading and verifying the release | This adapter |
| Running the bundled binary against the caller workspace | This adapter |
| Projecting exit state into job result, summary, diagnostic artifact | This adapter |
| Publishing required branch/tag rules (repository settings) | Repository administrators (documented, not automated) |

## 3. Non-goals

Out of scope by design (adopted decisions):

- **Checks API / GitHub App**: Actions jobs already create check runs; a custom
  GitHub App is unnecessary and would add a privileged external service.
- **SaaS control plane, dashboard, server**: no hosted state or UI.
- **Verification re-implementation**: the adapter never computes a verdict from
  raw findings or state files.
- **Upgrading unsupported/`UNKNOWN` to success**: any non-contracted state is
  surfaced as `UNKNOWN` or a mechanical exit projection, never as `PASS`.
- **Modifying Axiom Core**: Core gaps are recorded as prerequisites (see
  `docs/integration-contract.md` §5).

## 4. Trust and supply-chain model

### 4.1 Release identity (verified on official v0.8.0)

- Release tag and name: `v0.8.0` (immutable, published 2026-12-28),
  source commit `01d1055f90c13b4db51c62e2b34dd7722fcca4bb`.
- Assets (4):
  - `axiom-bundle-v0.8.0-linux-x86_64.tar.gz`
    (sha256 `0e22971ea21c2830f70f193bc15fce103e0b907222ee0dd4497832845639fc2a`)
  - `manifest.json` (`schemaVersion: axiom.release-bundle.manifest.v1`,
    sha256 `db74fda7c16952fd46694c4c25b3270bdb80d07b7a29f0f3be345dabf3fe671f`)
  - `SHA256SUMS` (covers tarball + manifest)
  - `attestation-bundle.jsonl`
- Tarball top-level directory: `axiom-v0.8.0-linux-x86_64/`.
- `manifest.version` is `0.8.0` (no `v`), `manifest.tag` is `v0.8.0`,
  `manifest.binarySha256` is
  `bddb819409377228ef2d45b5e43fa0ede5221a7bccd50d7681e7329b186bcbd5`, and
  `manifest.runtimeContractSha256` is
  `eec3bae4976a436e9faf1945e2c93d460fb93467f4d52d5a33e9e4af02493b58`
  (matching the bundled `config/runtime/axiom.runtime-contract.json`).
- `v0.8.0` adds the separate evidence-capsule CLI surfaces
  (`ax cert capsule-export`, `ax cert capsule-verify --json`,
  `axiom.cert-capsule-verify.v1`); `ax prove --capsule-out` is removed. The
  official bundle does not carry `config/policy/merge_admission.json`, so
  `capsule-export` fails closed on the official bundle (it requires the policy
  bytes for `policyScope`); the adapter records that honestly as
  `capsule-status=not-produced` on the official v0.8.0 bundle; official
  v0.8.1+ bundles carry the policy bytes so the policy requirement is met from
  the release assets alone.
- Previous releases: `v0.7.3` (source `9ca38028...`, bundle sha256
  `2a4d441e...`, binary `d750f2e3...`, runtime contract `efe6e6c7...`),
  `v0.7.2` (source `7b113013...`, bundle sha256 `c9bbda5f...`, binary
  `9db3bf48...`, runtime contract `e9848f2f...`) and `v0.7.1`
  (source `ef41100e...`, no `runtimeContractSha256`).

### 4.2 What the attestation actually covers

Verified against the v0.7.1, v0.7.2 and v0.7.3 assets:

| Artifact | Attested? | Covered by `SHA256SUMS`? |
|---|---|---|
| tarball | **Yes** (trust root) | Yes |
| `manifest.json` | No | Yes |
| `SHA256SUMS` | No | No |
| `attestation-bundle.jsonl` | No (produced after signing) | No |

`manifest.json` and `SHA256SUMS` are **unsigned metadata**. They are useful for
binding and accidental-corruption detection, but they are not trust anchors. The
adapter therefore:

1. Verifies the tarball with `gh attestation verify --bundle ... --repo
   Archright/Axiom --signer-workflow Archright/Axiom/.github/workflows/release-ship.yml
   --source-ref refs/heads/main --predicate-type https://slsa.dev/provenance/v1
   --deny-self-hosted-runners`.
2. Reads the attested certificate `sourceRepositoryDigest` and requires
   `manifest.sourceCommit` to equal it.
3. Requires `manifest.bundleSha256` to equal the tarball digest and
   `manifest.binarySha256` to equal the extracted `ax` digest.
4. Rejects unsafe tar paths (absolute paths, `..`, entries outside the expected
   top-level directory) before extraction.
5. Uses `SHA256SUMS` only as a secondary consistency check.

`--signer-repo` alone does **not** pin the signing workflow path or ref; the
adapter uses `--signer-workflow` (and `--source-ref`). `--signer-repo` and
`--signer-workflow` are mutually exclusive in the gh CLI.

For true air-gapped verification, `--custom-trusted-root` is additionally
required. The Action performs online lookup/verification through `gh`.

### 4.3 Runtime

Core's distribution contract (`productization_contract.md` §1b, Core main) lists
public runtime requirements: Nim 2.2.10, Z3 4.13.3, Lean 4.33.0/elan, git, and
libpcre3. Core `main` (P3, `docs/spec/runtime_contract.md`) now ships
`config/runtime/axiom.runtime-contract.json` in the bundle, digest-bound by
`manifest.runtimeContractSha256`, and exposes `ax version --preflight [--json]`
returning `axiom.runtime-preflight.v1` (`READY` exit 0 / `NOT_READY` exit 3).
The manifest is the single authority for versions, official sources, and pinned
asset digests; Core's contract explicitly provides no installer, so the adapter
consumes the verified manifest to provision REQUIRED components. Note that the
GitHub-hosted `ubuntu-24.04` image preinstalls neither `libpcre3` nor
Z3 4.13.3, so this provisioning is required for a clean runner.

- Official `v0.7.1` has no preflight command and no contract manifest in its
  bundle; the adapter runs `ax version` after extraction for diagnostics only and
  does not provision a toolchain.
- Official `v0.7.2` is the first release carrying the contract manifest and
  preflight (`READY` on `linux-x86_64` with `z3` 4.13.3, `git`, `libpcre3`;
  `nim`/`lean` CONDITIONAL and not selected without lanes). On releases whose
  manifest carries `runtimeContractSha256`, the adapter verifies the bundled
  contract file against that digest, provisions the `REQUIRED` components from
  Core's manifest (`z3` temp extraction + `AXIOM_Z3_PATH`/PATH; `libpcre3`
  pinned `.deb` materialized into `/usr/lib/x86_64-linux-gnu` + `ldconfig` when
  absent, requiring root/sudo; `git` presence), provisions lane-selected
  CONDITIONAL components (`charon`/`rustup`/`lean` for `rust-lane`; pinned
  `nim` 2.2.10 for the contract-derived replay lane when a proposal's bundle
  spec stamps a replay harness), requires preflight `READY` for
  `linux-x86_64` and the requested lanes before `ax prove`, and fails closed
  otherwise (`verdict=UNKNOWN`, no verification verdict). Replay-stamping
  lanes additionally resolve the subject's replay dependency roots
  (`AXIOM_REPLAY_DEP_PATHS` override wins wholesale, else the closure derived
  from the subject lock — `nix/libp2p.lock`, `nimble.lock`, or `Cargo.lock` —
  staged at each locked full 40-hex revision and re-verified against the lock,
  else a populated Nimble store); missing or invalid roots fail closed before
  prove with a named prerequisite instead of silently degrading to
  `propositionVerdict=UNKNOWN`, and a malformed lock or a staged-HEAD mismatch
  fails closed rather than building a different closure. The adapter does not
  duplicate the component table or hardcode spec ids; the verified manifest and
  bundle catalog drive provisioning, and preflight is the final READY
  authority.

### 4.4 Subject identity

- The subject is the checked-out repository (`GITHUB_REPOSITORY`) at
  `git rev-parse HEAD` in the subject checkout (`subject-path`, default workspace
  root).
- Axiom propositions schema v2 requires a 40-hex SHA-1 `subject.commit`. A
  SHA-256 git checkout (64-hex HEAD) is rejected fail-closed with an explicit
  adapter error; this repository itself uses SHA-256 objects, so smoke tests use
  a SHA-1 fixture subject checkout.
- For `pull_request`, GitHub sets `GITHUB_SHA` and the default checkout to the
  PR merge commit (`refs/pull/N/merge`), not `github.event.pull_request.head.sha`.
  For `merge_group`, `GITHUB_SHA` is the merge group SHA. The adapter documents
  this explicitly to avoid subject-identity confusion.
- Proposition documents (schema v2) must declare `subject.repository` and an
  exact 40-hex `subject.commit`. The Action never rewrites the document.
  - **`legacy` mode (e.g. v0.7.1):** the declared commit must equal the checkout
    HEAD exactly. `AXIOM_SUBJECT_REPOSITORY` and `AXIOM_SUBJECT_COMMIT` are
    passed as official env cross-checks and reject mismatch (`SUBJECT_MISMATCH`,
    exit 3).
  - **`ci-result` mode:** Core measures the `--project` checkout itself
    (`execution-bound`): worktree root, clean tracked tree, HEAD commit/tree, and
    normalized `origin` remote. The declared repository must match the measured
    repository and the declared commit must be equal to, or an ancestor of, the
    measured HEAD (covering a PR-head declaration with a merge-commit checkout);
    the measured identity is bound and recorded in `subjectBinding`. The adapter
    passes `AXIOM_SUBJECT_REPOSITORY` but not `AXIOM_SUBJECT_COMMIT` (which would
    force exact equality and reject the allowed ancestor case).

## 5. Component design

- **`action.yml`** — Composite Action metadata: seven inputs (`axiom-release-tag`,
  `proposals-path`, `subject-path`, `subject-repository`, `artifact-name`,
  `capsule-followup`, `bundle-followup`), 22 outputs (`exit-code`, `verdict`,
  `report-path`, `ci-result-path`, `diagnostics-annotation-count`,
  `diagnostics-omitted-count`, `capsule-status`, `capsule-path`,
  `capsule-verdict`, `capsule-integrity`, `capsule-claim-status`,
  `capsule-assessment-completeness`, `capsule-claim-assessments`,
  `capsule-provenance-status`, `bundle-status`, `bundle-path`,
  `bundle-verify-exit`, `bundle-evidence-digest`, `bundle-provenance-digest`,
  `bundle-digest`, `bundle-cert-count`, `bundle-required-legs`), one bash step
  plus the pinned upload step.
- **`scripts/lib/exit_projection.sh`** — pure, testable projection of exit code
  0/1/2/3/4 to `PASS`/`VERIFICATION_FAILURE`/`INTERNAL_ERROR`/`INVALID_INPUT`/
  `NOT_CURRENT`/`UNKNOWN`, and the in-contract state-accounting check.
- **`scripts/lib/ci_authority.sh`** — verification-authority projection and
  fail-closed binding (issue #29): selects `scope-lock` for the Rust lane with a
  workspace scope lock and `propositions` for other lanes, projects the
  `axiom.github.verdict-authority.v1` record verbatim from Core's display
  rollup, validates the binding after `diagnostic.json` is written (rejecting
  `MALFORMED_CLAIM_IR`/`CAPABLE`/attempted propositions under scope-lock,
  unattempted/INCAPABLE propositions under a proposition-driven `PASS`, digest
  or target mismatches, overlays, and non-verified `PASS` units), and renders
  the authority rows in the job summary.
- **`scripts/lib/ci_contract.sh`** — validation of Core's `axiom.ci-result.v1`
  and `axiom.runtime-preflight.v1` documents against the release binary,
  checkout identity, and binding mode; `ci_result_verdict` prints Core's
  `runOutcome.verdict` verbatim.
- **`scripts/lib/ci_diagnostics.sh`** — validation and rendering of Core's
  optional `axiom.ci-diagnostics.v1` block (`axiom.ci-result.v1` `diagnostics`)
  as non-authority GitHub workflow annotations: Core `severity` mapped 1:1 to
  `::error`/`::warning`/`::notice`, Actions toolkit escaping
  (`gha_escape_data`/`gha_escape_property`), path safety, per-severity cap of
  10, emission summary. Diagnostics never change the verdict or exit code, and
  a malformed block is ignored.
- **`scripts/lib/ci_capsule.sh`** — v0.8.0 evidence-capsule follow-up:
  `capsule_version_supported` (manifest version `X.Y.Z` >= `0.8.0`),
  fail-closed validation of `axiom.cert-capsule-export.v1` and
  `axiom.cert-capsule-verify.v1` (closed schema, D7 fields, no claim-status
  promotion), and `capsule_consume` running `ax cert capsule-export` then
  `ax cert capsule-verify --capsule ... --json` as a non-authority follow-up.
  The follow-up is opt-in (`capsule-followup` input, default `false`); all
  capsule outputs are cleared whenever `capsule-status` is not `produced`.
- **`scripts/lib/ci_bundle.sh`** — v0.9.0 Evidence Bundle v2 follow-up:
  `bundle_version_supported` (manifest version `X.Y.Z` >= `0.9.0`),
  `bundle_verifier_check` (extracted `evidence-verify` digest equals
  `manifest.evidenceVerifierSha256`), fail-closed validation of
  `axiom.cert-export.v1`, `axiom.cert-verify-export.v1`, and
  `axiom.evidence-bundle.verify.v1`, proof-state proposition/target builders,
  and `bundle_consume` running `ax cert export` → `ax cert verify-export` →
  `evidence-verify export --canonical-export` → `evidence-verify verify
  --profile core --json` as a non-authority follow-up. The follow-up is opt-in
  (`bundle-followup` input, default `false`); all bundle outputs are cleared
  whenever `bundle-status` is not `produced`, and the `evidence-bundle/`
  directory is removed on any failure.
- **`scripts/lib/ci_runtime.sh`** — Core runtime-contract consumption: validates
  `axiom.runtime-contract.v1` fail-closed, derives official download URLs from
  Core's manifest (`officialSource` + pinned `sha256` assets, no version table),
  derives a minimal contract lane for a required component
  (`runtime_contract_lane_for_component`), provisions `REQUIRED` components
  (`z3` temp extraction + `AXIOM_Z3_PATH`/PATH; `libpcre3` pinned `.deb`
  materialized into `/usr/lib/x86_64-linux-gnu` + `ldconfig` only when absent,
  requiring root/sudo; `git` presence) plus lane-selected CONDITIONAL
  components (`charon`/`rustup`/`lean` for `rust-lane`, pinned `nim` 2.2.10 for
  the replay lane), records unselected `CONDITIONAL` components as skipped, and
  writes `runtime-bootstrap.json` (`diagnostic.json.runtimeBootstrap`). Core
  preflight remains the READY authority; the subject tree is never touched.
- **`scripts/lib/ci_replay.sh`** — replay prerequisite helpers: resolves
  proposal `specId`s against the verified bundle's `config/spec/**/*.json`
  catalog to detect replay-stamping specs without hardcoding ids; assesses
  `AXIOM_REPLAY_DEP_PATHS` (override, normalized like Core), the subject-lock
  derived closure, or a populated Nimble store and fails closed when
  absent/invalid; asserts staged roots against the declared lock revisions and
  expected proposition verdicts (`DISPROVED` vs degraded `UNKNOWN`).
- **`scripts/lib/ci_replay_closure.sh`** — subject replay dependency closure
  resolver: pure parsers for a Nimble schema-v2 lockfile (`nix/libp2p.lock` /
  `nimble.lock`) and `Cargo.lock`, the `*.nimble` requires diagnostic fallback
  when no lock exists, and the staging half (`git init` + `fetch --depth=1
  <rev>` + `checkout` + HEAD verification, submodules honoured; Cargo git
  dependencies at their recorded rev and registry crates via `cargo vendor
  --locked`) that produces
  the `AXIOM_REPLAY_DEP_PATHS` roots and the `derivedFrom`/`packages` summary
  recorded in `replay-prerequisites.json`. Fail-closed: a non-40-hex
  `vcsRevision`, unsupported `downloadMethod`, malformed lock, or staging
  failure is an error, never a silent skip or "latest".
- **`scripts/run-axiom.sh`** — download → verify → select contract mode →
  provision runtime from verified contract → preflight/run → consume CI result
  or project exit → project and bind verification authority → render optional
  diagnostics → optional capsule follow-up → optional bundle follow-up →
  persist.
- **`tests/test_exit_projection.sh`**, **`tests/test_ci_authority.sh`**,
  **`tests/test_ci_diagnostics.sh`**,
  **`tests/test_ci_contract.sh`**, **`tests/test_ci_capsule.sh`**,
  **`tests/test_ci_bundle.sh`**, **`tests/test_ci_runtime.sh`**,
  **`tests/test_ci_replay.sh`**, **`tests/test_ci_replay_closure.sh`** — unit
  tests using synthetic contract fixtures (`tests/fixtures/`).
- **`docs/integration-contract.md`** — what is contracted now vs. Core
  prerequisites.
- **`docs/adr/0001-composite-action.md`** — why a Composite Action.

## 6. GitHub platform usage

- **Job check**: the workflow's job status is the required check; no Checks API
  call is made. Note that a skipped job reports success and that path/branch
  filters can leave required checks pending; the Action should be invoked from
  an always-evaluated job.
- **Permissions**: `contents: read` for the caller's checkout is the baseline;
  the Action itself downloads public release assets and artifact upload uses the
  runner runtime token. `actions: write` is not documented as required for
  same-run upload, but public repository artifacts are readable by anyone with
  repository read access.
- **Pinning**: callers must reference this Action by full commit SHA. The
  Action's own `uses:` are pinned to SHA-1 commit SHAs of third-party actions
  (`actions/checkout`, `actions/upload-artifact`). Reusable workflows, if added
  later, must also be referenced by SHA (workflow lockfiles do not pin job-level
  reusable workflows).
- **SHA-256 repository**: this repository uses Git's SHA-256 object format
  (64-hex commit IDs), which GitHub Actions accepts as full-length commit SHAs
  (actions/runner supports 64-character SHAs). A caller pins it as
  `uses: Archright/Axiom_for_Github_Actions@<64-hex commit>`; the pinned
  reference is exercised by `.github/workflows/pinned-consumer.yml`. Because
  Axiom propositions schema v2 only accepts 40-hex SHA-1 commits, the subject
  checkout must be a SHA-1 repository (use `subject-path` when the caller's own
  checkout is SHA-256).
- **Fork PRs**: `pull_request` runs the workflow file from the PR merge commit;
  secrets are not passed and the token is read-only for public fork PRs, but
  fork authors can still modify workflow steps. `pull_request_target` with
  untrusted code execution is prohibited; it is also blocked by default on
  public repositories since 2026-12-02 unless explicitly allowed.
- **Artifacts**: `actions/upload-artifact@v7.0.2` is pinned by SHA. Artifacts
  are immutable per run; `overwrite: true` replaces them with a new artifact ID.
  Default retention is 90 days.
- **Repository protection** (active on this repository, applied via ruleset API):
  - `main-branch-protection` (target `branch`, `~DEFAULT_BRANCH`): blocks branch
    deletion and non-fast-forward updates, requires changes through a pull
    request, and requires the `Static validation`,
    `Smoke run pinned Axiom release`, and
    `Real public SHA-1 subject verification` checks with strict (up-to-date
    branch) policy. `bypass_actors` is empty.
  - `release-tag-protection` (target `tag`, `refs/tags/v*`): restricts creation,
    update, and deletion of `v*` tags. `bypass_actors` is empty.
  - Direct pushes to `main` and creation of `v*` tags are rejected
    (`GH013 repository rule violations`); changes merge through pull requests
    once the required checks pass.

## 7. Delivery stages

1. **Contract first** (this repository): integration contract, ADR, minimal
   executable skeleton. **Done** (PR #1, commit `63d2135`).
2. **Core prerequisites**: official execution-bound subject binding (P1),
   canonical external-subject CI result (P2), runtime contract/preflight (P3),
   public schema (P5). **Released in official `v0.7.2`** and **consumed by this
   adapter** in `ci-result` mode (manifest `runtimeContractSha256` gate). CI
   (`smoke`, `real-subject`, `pinned-consumer`) pins `v0.9.1` and exercises the
   canonical `axiom.ci-result.v1` path end to end. `v0.7.3` adds the optional
   P6 diagnostics surface (Core-resolved unit locations rendered as
   non-authority GitHub workflow annotations; see
   `docs/integration-contract.md` §1.6.1). `v0.8.0` adds the evidence-capsule
   CLI surfaces consumed as a non-authority follow-up
   (`docs/integration-contract.md` §1.6.2); the official v0.8.0 bundle does not
   carry the policy bytes `capsule-export` requires, so export fails closed
   there (repaired in v0.8.1). `v0.9.0` adds the standalone `evidence-verify`
   binary in the release bundle and Core's canonical admission export transition
   (`evidence-verify export --canonical-export`, `--profile core|full`,
   `--require-leg`), consumed as an opt-in non-authority follow-up
   (`docs/integration-contract.md` §1.6.3); official v0.9.1 adds the six
   policy digest inputs `evidence-verify export` hashes to the release bundle
   (v0.9.0 carried only `config/policy/merge_admission.json`, so export failed
   closed on the immutable assets).
3. **Minimal vertical slice**: run the pinned release in CI against a real
   subject with an accepted proposition document. **Done** (CI `smoke` job and
   `.github/workflows/pinned-consumer.yml` pinning this Action by 64-hex commit).
   **Done for a real public SHA-1 subject**: CI `real-subject` job verifies
   `iftech/nim-libp2p@583f2c2e…` against the bundle-pinned
   `SPEC-LIBP2P-TICKET-WAIT` overlay (`libp2p/protocols/kademlia/protobuf.nim`
   blob `7c1b8843…`), producing exit 1, `runOutcome.verdict=FAIL`
   (`gateVerdict=FAIL`), a CAPABLE proposition and a `SPEC-LIBP2P-TICKET-WAIT`
   unit — the actual 32-bit wait truncation defect reproduced on a public
   subject. (Under v0.7.1 the job used `iftech/nim-libp2p@d9e8769c…` +
   `SPEC-LIBP2P-BV-SLICE` → `INCONCLUSIVE`; v0.7.2 added the presence-optional
   ticket-wait overlay, whose blob pin fails closed on the `d9e8769c` tree
   because its `protobuf.nim` differs, so `d9e8769c` is no longer a valid
   `v0.7.2` real-subject fixture — see `docs/integration-contract.md` §1.6.)
4. **Supply-chain and compatibility verification**: immutable release and
   attestation-policy checks, pinned caller reference, platform extension (e.g.
   linux-arm64, macOS) behind explicit interface review. Attestation policy and
   pinned caller reference are exercised in CI; additional platforms remain open
   and are not advertised.
5. **Evidence expansion**: Evidence Bundle/replay and richer GitHub diagnostics
   only after Core publishes and distributes the relevant interfaces (P4).
   P6 (Core-resolved diagnostics rendered as non-authority GitHub workflow
   annotations) is released in official `v0.7.3` and consumed by this adapter.
   P4 A2 (v0.8.0 `ax cert capsule-export` / `ax cert capsule-verify --json`,
   `axiom.cert-capsule-verify.v1`) is consumed as a non-authority follow-up;
   the official v0.8.0 bundle does not carry the policy bytes `capsule-export`
   requires, so export fails closed on the official bundle (v0.8.1+ bundles
   carry the policy bytes) and the adapter records `capsule-status=not-produced`
   honestly. P4 B2/B3 (v0.9.0 `evidence-verify` in the official bundle and the
   canonical-export bundle chain; v0.9.1 export policy digest bundle payload)
   is consumed as an opt-in non-authority follow-up (`bundle-followup`, default
   `false`), kept to `--profile core` (bundle-only legs;
   kernel/provenance/mergeAuthority stay `NOT_CHECKED`).
