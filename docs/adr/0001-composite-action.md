# ADR-0001: Composite Action as the GitHub Integration Mechanism

## Status

Accepted — 2026-12-25

## Context

Axiom Core (`Archright/Axiom`) owns verification semantics and publishes
official binary release bundles (`vX.Y.Z`) with a tarball, manifest, checksums,
and artifact attestation. This repository is a separate Platform Integration
Adapter (see Core's `docs/agents/operations.md` for the boundary).

We need a minimal GitHub surface that:

- runs the pinned official Axiom release against a caller repository;
- keeps Axiom Core as the single verification authority;
- does not require hosting a service, a GitHub App, or a privileged token;
- is cheap to audit and test;
- does not expose interfaces that Core has not contracted.

Alternatives considered:

1. **JavaScript Action** — requires a bundled `dist/` and a Node runtime
   dependency chain, which adds an opaque built-artifact surface to audit. Rejected.
2. **Standalone distributed executable** — would need its own release pipeline,
   signing, and cross-platform builds, duplicating the supply chain. Rejected.
3. **Reusable workflow** — viable for richer job orchestration, but it forces
   the caller's job layout and permissions, and reusable workflow references must
   be SHA-pinned. Deferred; a Composite Action composes into callers more
   directly and can coexist with a workflow later.
4. **Checks API / GitHub App** — requires a privileged App, installation
   management, and check-run lifecycle handling. Native Actions job checks
   already satisfy the required-status-check use case. Rejected.
5. **SaaS / server / dashboard** — out of scope; adds a hosted trust and state
   surface with no contractual need. Rejected.

## Decision

Adopt a **Composite Action** (`action.yml`) with:

- `runs.using: composite` and an explicit `shell: bash` step;
- a thin, auditable bash wrapper (`scripts/run-axiom.sh`) with pure, unit-tested
  libraries: `scripts/lib/exit_projection.sh` (mechanical exit projection) and
  `scripts/lib/ci_contract.sh` (validation of Core's `axiom.ci-result.v1` and
  `axiom.runtime-preflight.v1` documents);
- inputs limited to the verified release tag, the proposals document path, the
  subject path/repository, and the diagnostic artifact name;
- outputs: raw `ax prove` exit code, `verdict` (Core's `runOutcome.verdict` on
  CI-contract releases; mechanical exit projection on earlier releases),
  `report-path` (opaque proof-state copy), and `ci-result-path` (validated
  canonical `axiom.ci-result.v1` document on CI-contract releases);
- upload of an **Axiom CI Diagnostic Artifact** via a SHA-pinned
  `actions/upload-artifact`.

The Action treats the official tarball's artifact attestation as the trust root
and binds manifest fields and the extracted binary to it. It never re-derives
Axiom verdicts.

## Amendment (2026-12-27): Core CI contract consumption

Core shipped P1/P2/P3/P5 (merged on Core `main` at `26f8c554...`; first official
release v0.7.2, `7b113013...`): execution-bound subject binding
(`ax prove --subject-binding execution-bound`), the canonical CI result
(`ax report --ci-result`, `axiom.ci-result.v1`, public schema), and the runtime
contract/preflight (`ax version --preflight --json`,
`manifest.runtimeContractSha256`). The Action consumes these without changing
its mechanism: the verified manifest selects the contract mode.

- **Mode selection** is data-driven from the attested release manifest:
  `runtimeContractSha256` present (v0.7.2+) → `ci-result` mode; absent → `legacy` mode
  (v0.7.1). The flag is never passed to a release whose
  manifest does not declare the contract (v0.7.1 silently ignores
  `--preflight`, so the manifest field is the reliable gate).
- **`ci-result` mode** verifies the bundled runtime contract digest, requires
  preflight `READY`, runs `ax prove` with `execution-bound` binding (Core
  measures the checkout; declared commit may be HEAD or an ancestor), then
  runs `ax report --ci-result` and consumes `runOutcome.verdict` verbatim after
  validating schema identity, producer binary digest, subject binding,
  read-path identity, verdict/gate/exit consistency. Any failure fails closed
  (`verdict=UNKNOWN`, document removed, non-zero adapter exit).
- **`legacy` mode** is unchanged (static declared pin, mechanical exit
  projection, exit 1 collapses `FAIL`/`BLOCKED`/`INCONCLUSIVE`).
- No new trust root is introduced: the runtime contract is bound by
  `manifest.runtimeContractSha256`, which is bound to the attested tarball by
  the existing verification chain.
- **Official v0.7.2** (`7b113013...`, 2026-12-27) is the first release carrying
  the contract (`manifest.runtimeContractSha256 = e9848f2f...733616f`); the
  mode was verified against the real v0.7.2 assets with the real binaries
  (`INCONCLUSIVE` on the SHA-1 smoke fixture, `FAIL` on the public
  `iftech/nim-libp2p@583f2c2e...` ticket-wait subject) and is unit-tested with
  synthetic fixtures. CI (`smoke`, `real-subject`, `pinned-consumer`) pins
  v0.7.2 and exercises `ci-result` end to end.
- Core's v0.7.2 presence-optional ticket-wait overlay fails closed on trees
  containing a same-path module with different bytes; the `real-subject` job
  therefore moved from `d9e8769c + SPEC-LIBP2P-BV-SLICE` (valid on v0.7.1) to
  the overlay's own pinned public commit `583f2c2e + SPEC-LIBP2P-TICKET-WAIT`.

## Consequences

Positive:

- No Node build artifact; the whole adapter is reviewable as text.
- Caller controls workflow, triggers, permissions, and checkout.
- Native job status serves as the required check.
- Easy to unit test the projection logic locally.

Negative / constraints:

- Bash + common Linux tools are required; initial support is `linux-x86_64`
  only.
- Composite actions cannot read the `secrets` context; any secret must be passed
  explicitly.
- The `gh` CLI and `jq` must exist on the runner (standard on GitHub-hosted
  ubuntu runners).
- P1/P2/P3/P5 are released in official v0.7.2, P6 (optional Core-resolved
  diagnostics) in official v0.7.3, P4 A2 (evidence-capsule CLI surfaces)
  in official v0.8.0, and P4 B2/B3 (standalone `evidence-verify` and canonical
  Evidence Bundle v2 chain) in official v0.9.0/v0.9.1; all are consumed by the
  adapter in `ci-result` mode as non-authority additions. Runtime bootstrap is
  manifest-driven from the verified Core runtime contract; CONDITIONAL
  `nim`/`lean` remain caller-provided.

## Amendment (2026-12-27): P6 diagnostics consumption (v0.7.3)

Core v0.7.3 (`9ca38028...`, contract §3.8) adds an optional additive top-level
`diagnostics` block (`axiom.ci-diagnostics.v1`) to `axiom.ci-result.v1`:
per-unit `code`/`severity`/`message` and a Core-resolved `location` from the
measured checkout bytes (bound to the recorded module blob digest), or `null`.
The Action keeps its Composite Action mechanism and extends it only at the
output surface:

- `scripts/lib/ci_diagnostics.sh` validates the block (closed vocabulary and
  pairing, ordering, cap/consistency, safe relative path, 1-based line range)
  and renders each item as a GitHub workflow annotation with the Core
  `severity` mapped 1:1 (`error`→`::error`, `warning`→`::warning`,
  `info`→`::notice`), Actions toolkit escaping, `file/line/endLine/title`
  properties only when Core resolved a location, and a per-severity cap of 10.
- Two new outputs (`diagnostics-annotation-count`, `diagnostics-omitted-count`)
  expose the emission counts; `diagnostic.json` records the emission summary.
- Annotations are non-authority: they never change the step/job outcome
  (Actions runner `CommandResult` is untouched by `AddIssue`), the
  verdict remains `runOutcome.verdict`, and a malformed block is ignored.
- No new trust root, no Core re-derivation, no Checks API, no diagnostics from
  declared `source_location`/spec `sourceLines`.

## Amendment (2026-12-28): P4 A2 evidence-capsule consumption (v0.8.0)

Core v0.8.0 (`01d1055f...`, ADR-0125 D1–D9, contract §3.4/§4.4) adds the
evidence-capsule CLI surfaces as separate commands: `ax cert capsule-export
--state-file <state> --out <dir> [--proposals <path>] --json`
(`axiom.cert-capsule-export.v1`, exit 0/1/2) and `ax cert capsule-verify
--capsule <dir> --json` (`axiom.cert-capsule-verify.v1`, exit 0/1/2), and
removes `ax prove --capsule-out`. The Action keeps its Composite Action
mechanism and consumes the surfaces as a non-authority follow-up:

- `scripts/lib/ci_capsule.sh` gates on the verified manifest version
  (`X.Y.Z >= 0.8.0`) and the in-contract prove outcome (exit 0/1 with a
  persisted state), validates both Core documents fail-closed (closed schema,
  D7 fields, PASS/FAIL couplings, no claim-status promotion), and runs export
  followed by verify only on export PASS. The export is a follow-up command
  whose re-executed replay never touches the prove exit or `runOutcome`.
- Five outputs (`capsule-status`, `capsule-path`, `capsule-verdict`,
  `capsule-claim-status`, `capsule-provenance-status`) and the
  `capsule-summary.json` / `diagnostic.json.capsule` summary expose Core's
  validated fields verbatim; `capsule-status` is `produced` only when both
  commands PASS (`not-produced` otherwise, `not-attempted` when not eligible,
  `unsupported` before v0.8.0).
- Non-authority: capsule results never change `verdict`, `exit-code`, or the
  step/job outcome; capsule-verify `verdict` is capsule-directory verification,
  not a subject verdict; offline `claimStatus`/`provenanceAnchorStatus` stay
  `UNKNOWN` and are never promoted.
- Real v0.8.0 verification: the official bundle carries no
  `config/policy/merge_admission.json` (required by `capsule-export` for
  `policyScope`), so on the official bundle export fails closed
  (`policy file unreadable`) and `capsule-status=not-produced`; against a root
  that resolves the policy bytes with the recorded replay dependencies, the
  same binary exports and verifies a `replay_observation` capsule
  (`verdict=PASS`, `capsuleIntegrity=PASS`, `assessmentCompleteness=COMPLETE`,
  `claimStatus=UNKNOWN`, `provenanceAnchorStatus=UNKNOWN`).
- CI (`smoke`, `real-subject`, `pinned-consumer`) pins `v0.8.0` and asserts
  the honest `not-produced` capsule outcome with verdict/exit unchanged.

## Amendment (2026-12-28): P4 B3 Evidence Bundle v2 consumption (v0.9.0)

Core v0.9.0 ships the standalone `evidence-verify` binary in the release
bundle (root `evidence-verify`, digest-bound by
`manifest.evidenceVerifierSha256`, optional `manifest.verifierBuildId`) and
lands the canonical admission export transition (evidence bundle v2 section
11.2a / productization contract section 1b amendment):

- `evidence-verify export <state> <owner/repo> <commit> <base-sha>
  <subject-root> <out-dir> --canonical-export <dir> --propositions <path> ...`
  consumes the canonical admission export set produced by `ax cert export`
  instead of walking the vault; the certificate bodies do not persist the
  canonical proposition text, so the caller supplies the
  `propositionHash` -> `canonicalProposition` map from the proof state.
- `evidence-verify verify <bundle-dir> --profile core --json` requires the
  bundle legs only (`bundleContent`, `certEvidence`, `subjectBinding`) and
  emits `axiom.evidence-bundle.verify.v1` with `requiredLegs`; a required
  non-PASS leg (`NOT_CHECKED`/`SKIPPED`) is FAIL (exit 1), and `--require-leg`
  adds individual required legs. Exit codes are 0 PASS, 1 FAIL, 2 usage/IO,
  3 KERNEL_SKIPPED.

The Action keeps its Composite Action mechanism and consumes the surface as an
opt-in, non-authority follow-up:

- `scripts/lib/ci_bundle.sh` gates on the verified manifest version
  (`X.Y.Z >= 0.9.0` with a 64-hex `evidenceVerifierSha256`) and the
  in-contract prove outcome (exit 0/1 with a persisted state), validates the
  extracted `evidence-verify` digest against the manifest, and runs
  `ax cert export --json` (targets = proof-state sealed `canonicalEvidence`
  keys) -> `ax cert verify-export --json` -> `evidence-verify export
  --canonical-export <dir>` -> `evidence-verify verify --profile core --json`.
  Every document is validated fail-closed (`axiom.cert-export.v1`,
  `axiom.cert-verify-export.v1`, `axiom.evidence-bundle.verify.v1`); any
  refusal or non-PASS verdict yields `bundle-status=not-produced` and removes
  the `evidence-bundle/` directory.
- Eight outputs (`bundle-status`, `bundle-path`, `bundle-verify-exit`,
  `bundle-evidence-digest`, `bundle-provenance-digest`, `bundle-digest`,
  `bundle-cert-count`, `bundle-required-legs`) and the `bundle-summary.json` /
  `diagnostic.json.bundle` summary expose Core's validated fields verbatim;
  `bundle-status` is `produced` only when all steps PASS (`not-produced`
  otherwise, `not-attempted` when not eligible or opt-in is off, `unsupported`
  before `v0.9.0`).
- Non-authority: bundle results never change `verdict`, `exit-code`, or the
  step/job outcome; the bundle verify outcome verifies a bundle directory
  (self-consistency and certificate identity recomputation), not the subject,
  and is never mapped into `runOutcome.verdict`. `--profile core` leaves
  `kernel`, `provenance`, and `mergeAuthority` `NOT_CHECKED`; the adapter never
  promotes them and does not run `--kernel` or call the checks/ruleset APIs.
- Official `v0.9.1` adds the six policy digest inputs `evidence-verify export`
  hashes into `manifest.policy.policyDigest` (v0.9.0 carried only
  `config/policy/merge_admission.json`, so export failed closed on the
  immutable release assets).
- CI (`smoke`, `real-subject`, `pinned-consumer`) pins `v0.9.1` and asserts
  the bundle follow-up summary with verdict/exit unchanged.

## Amendment (2026-12-29): Core runtime contract bootstrap

Core `v0.9.1` ships `config/runtime/axiom.runtime-contract.json`
(`axiom.runtime-contract.v1`), digest-bound by `manifest.runtimeContractSha256`,
listing REQUIRED and CONDITIONAL components with `officialSource` and pinned
`sha256` assets. Core's contract explicitly leaves installation to the consumer
(the internal `setup-axiom-toolchain` action is not a public interface). The
adapter now consumes the verified manifest to provision REQUIRED components —
still without deciding readiness (Core `ax version --preflight --json` is the
final authority):

- `scripts/lib/ci_runtime.sh`: fail-closed contract validation, manifest-driven
  asset URL derivation, and provisioning. `z3` is extracted under `$RUNNER_TEMP`
  and exported via `AXIOM_Z3_PATH` plus `PATH`; `libpcre3` is installed from the
  pinned `.deb` only when absent from the host; `git` is presence-only;
  CONDITIONAL `nim`/`lean` are recorded as skipped and never provisioned.
- `scripts/run-axiom.sh` reorders contract verification + provisioning before
  `ax version`/preflight; `diagnostic.json.runtimeBootstrap` records the summary.
- Refuted implementation assumptions: (a) `LD_LIBRARY_PATH` for a temp `.deb`
  extraction cannot satisfy Core's `ldconfig -p`/canonical-dir preflight probe,
  so libpcre3 materialization into `/usr/lib/x86_64-linux-gnu` + `ldconfig`
  requires root/sudo and is documented honestly; (b) `nim`/`lean` assets are
  not uniformly resolvable (lean's pinned asset is an elan installer under a
  different repo) and the adapter has no lane-selection path, so they stay out
  of scope; (c) CI's pinned-consumer must be re-pinned after the adapter merge
  and its manual install step removed.
- CI smoke/real-subject/pinned-consumer no longer manually install libpcre3 or
  z3; clean Ubuntu 24.04 runs provision them from the verified Core manifest.

## Follow-up

Revisit a reusable workflow now that the runtime bootstrap slice is done:
the caller-side setup burden is reduced to checkout + one Action step, and a
reusable workflow can centralize `runs-on: ubuntu-24.04`, caller-repository
checkout (`actions/checkout` defaults to the caller repository), least
permission (`permissions: contents: read`), and the composite Action call pinned
by full 64-hex commit SHA. Limitations to keep explicit: called workflows can
only downgrade `GITHUB_TOKEN` (composite actions have no `permissions` key and
run under the job token); `secrets: inherit` is scoped to same org/enterprise;
fork PRs get read-only tokens/no secrets; reusable-workflow required checks
report as `<job> / <reusable job>`; and wrapper adoption changes job/check
structure. Keep the Composite Action as the low-level interface and do not
claim the wrapper is a transparent drop-in replacement.

Revisit an `--artifact`-style richer diagnostic only after Core publishes the
related interfaces. Keep `nim`/`lean` provisioning out of the adapter until
Core exposes honest lane selection; SHA-256 subject binding and proposals commit
ergonomics remain Core follow-ups (tracked in issue #20).
