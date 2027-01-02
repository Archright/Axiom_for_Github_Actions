# Axiom GitHub Integration

A thin GitHub integration layer for [Axiom](https://github.com/Archright/Axiom) verification.

This repository owns **platform integration only**: it verifies a pinned official Axiom
release, runs the bundled `ax` binary, projects Axiom's own exit state into a GitHub
diagnostic surface, and never decides a verification verdict of its own.

Axiom Core (`Archright/Axiom`) remains the single verification authority. See
[`docs/architecture.md`](docs/architecture.md) for the responsibility boundary and
[`docs/integration-contract.md`](docs/integration-contract.md) for what is and is not
contracted today.

## Status

The repository contains:

- `action.yml` — a Composite Action entry point.
- `scripts/run-axiom.sh` — the verification/execution wrapper, with pure
  `scripts/lib/exit_projection.sh`, `scripts/lib/ci_authority.sh`,
  `scripts/lib/ci_contract.sh`, `scripts/lib/ci_diagnostics.sh`,
  `scripts/lib/ci_capsule.sh`, `scripts/lib/ci_bundle.sh`,
  `scripts/lib/ci_runtime.sh`, and `scripts/lib/ci_replay.sh` libraries and
  `scripts/validate.sh` local checks.
- `.github/workflows/ci.yml` — static validation, a live smoke run against the
  pinned official release, and a real public SHA-1 subject verification.
- `.github/workflows/pinned-consumer.yml` — live verification that an external
  caller can pin this Action by its full commit SHA (running official `v0.10.4`
  in `ci-result` mode with the P6 diagnostics summary, the P4 A2 capsule
  follow-up summary, and the P4 B3 evidence-bundle follow-up summary asserted).
- `docs/` — architecture, integration contract, and the Composite Action ADR.

The Action exposes **only** interfaces that are real and verified against
official Axiom release artifacts. Repository files use deterministic LF line
endings (`.gitattributes`). Official **v0.7.2** (`7b113013...`,
2026-12-27) is the first release whose manifest carries
`runtimeContractSha256`; official **v0.7.3** (`9ca38028...`, 2026-12-27) adds
the optional Core-resolved `diagnostics` surface rendered as non-authority
GitHub annotations; official **v0.8.0** (`01d1055f...`, 2026-12-28) adds the
separate evidence-capsule CLI surfaces (`ax cert capsule-export`,
`ax cert capsule-verify --json`, `axiom.cert-capsule-verify.v1`) consumed as an
opt-in non-authority follow-up; official **v0.8.1** carries
`config/policy/merge_admission.json` in the release bundle (needed by
`capsule-export` for `policyScope`) and makes `capsule-export` usable from the
immutable release assets alone; official **v0.9.0** ships the standalone
`evidence-verify` binary in the release bundle (`manifest.evidenceVerifierSha256`,
optional `manifest.verifierBuildId`) and Core's canonical admission export
transition (`evidence-verify export --canonical-export`, `--profile core|full`,
`--require-leg`), consumed as an opt-in non-authority follow-up; official **v0.9.1**
carries the six policy digest inputs `evidence-verify export` hashes
(`config/decision_binding.waiver.json`, `config/policy/epoch_manifest.json`,
`config/policy/landing_required_gateway_tests.json`,
`config/policy/merge_admission.json`, `config/trusted_checker_closure.json`,
`config/trusted_writer_set.json`) in the release bundle, so export works from
the immutable release assets alone (v0.9.0 carried only
`config/policy/merge_admission.json`); official **v0.10.1** (`f47218c3...`,
2026-12-31) adds the Rust subject-lane runtime contract pins (`charon`
0.1.281, `rustup` toolchain `nightly-2026-09-17`, `lean` 4.33.0) and the
canonical Rust-lane proof state consumed by `runtime-lane: rust-lane` and
`scope-lock-path`; official **v0.10.2** (`b80f7c33...`, 2026-12-31) adds the
replay-confirmed evidence gate for the `DISPROVED` basis (#1754/#1759) and the
Rust typed read-only field projection slice (#1762); official **v0.10.3**
(`03f0c117...`, 2027-01-01) adds the accounting representation for terminal
non-attempt and carrier-passed-unsealed units (#1750/#1753/#1745), the
differential control carrier with the fail-closed `SPEC_INJECTION` `FAIL`
basis (#1760/#1781), and the Rust read-field corrections (#1731); official
**v0.10.4** (`a33803d1...`, 2027-01-02) binds claim-form verdicts to run
accounting and adds the required closed `runOutcome.evidenceClass` field
(#1778, closing #1779), resolves the examined-symbol/carrier certificate
identity and fails closed on an empty export scope (`CERT_NO_BODY_FOR_TARGET`,
#1775), and ships the source-grounded claim-v2 prove/replay slices
(#1785-#1792 for #1783); the `SPEC_INJECTION` basis it carries arrived in
v0.10.3 (#1781).
`v0.7.1` and earlier stay on the legacy path. Callers
should pin the Action by its full commit SHA, for example
`uses: Archright/Axiom_for_Github_Actions@<full-commit-sha>` (this SHA-256
repository uses 64-hex commit IDs, which the Actions runner accepts as
full-length commit SHAs).

| Input | Purpose |
|---|---|
| `axiom-release-tag` | Official Axiom release tag (`vX.Y.Z`). |
| `proposals-path` | Workspace-relative path to an Axiom proposals JSON document (schema v2). |
| `subject-path` | Optional workspace-relative path to the subject checkout (default: workspace root). Must be a SHA-1 checkout (40-hex HEAD). |
| `subject-repository` | Optional authoritative subject repository slug (default: `github.repository`). Set when the subject is a different repository than the caller. |
| `runtime-lane` | Optional Core runtime lane passed to `ax version --preflight --lane <lane>` and used to select the CONDITIONAL components the contract declares for it. Allowed: empty (default) or `rust-lane`. Empty selects `rust-lane` automatically when the subject checkout contains `Cargo.toml` (matching Core's `--project` dispatch). When a proposal selects a verified-bundle spec that stamps a replay harness, the adapter also selects the contract lane for the `nim` component automatically (contract-derived, no hardcoded spec id) and resolves replay dependency roots before prove: `AXIOM_REPLAY_DEP_PATHS` override (wins wholesale), else the closure derived from the subject lock (`nix/libp2p.lock` / `nimble.lock` / `Cargo.lock`, staged at pinned 40-hex revisions and verified), else a populated Nimble store; no lock and no store fails closed with the named diagnostic. On `rust-lane` with a workspace `scope-lock-path`, the scope lock is the verification authority and `proposals-path` is advisory (see "Verification authority" below and `docs/integration-contract.md` §1.6.4). |
| `scope-lock-path` | Optional workspace-relative path to a customer verification scope lock (`data/verification_scope.lock` schema v3). When set, the file is seeded verbatim into the state root at `data/verification_scope.lock` instead of the bundle's topic-neutral lock. Core remains the validator. On `rust-lane`, its `rust_targets` manifest is the declared verification authority; the adapter records and binds that authority fail-closed (`diagnostic.json.verdictAuthority`). |
| `artifact-name` | Name of the uploaded Axiom CI Diagnostic Artifact. |
| `capsule-followup` | Opt-in for the optional Core evidence-capsule follow-up (default `false`). Set to `true` to run `ax cert capsule-export` and, only on export PASS, `ax cert capsule-verify --json` after an in-contract prove run. Non-authority; never changes `verdict` or `exit-code`. |
| `bundle-followup` | Opt-in for the optional Core Evidence Bundle v2 follow-up (default `false`, v0.9.0+). Set to `true` to run `ax cert export --json`, `ax cert verify-export --json`, `evidence-verify export --canonical-export <dir>`, and `evidence-verify verify <bundle> --profile core --json` after an in-contract prove run. Non-authority; never changes `verdict` or `exit-code`. |

| Output | Meaning |
|---|---|
| `exit-code` | Exact `ax prove` process exit code (`0`/`1`/`2`/`3`/`4`). |
| `verdict` | On releases carrying Core's CI contract: Core's canonical `runOutcome.verdict` (`PASS` / `FAIL` / `BLOCKED` / `INCONCLUSIVE`) from `ax report --ci-result`. On earlier releases: mechanical projection of `exit-code` (`PASS` / `VERIFICATION_FAILURE` / `INTERNAL_ERROR` / `INVALID_INPUT` / `NOT_CURRENT` / `UNKNOWN`), where exit `1` collapses `FAIL`/`BLOCKED`/`INCONCLUSIVE`. |
| `report-path` | Path to the persisted proof-state copy in the diagnostic directory, if produced. |
| `ci-result-path` | Path to the canonical `axiom.ci-result.v1` document inside the diagnostic directory when the release carries Core's CI contract; empty otherwise. |
| `diagnostics-annotation-count` | Number of GitHub workflow annotations emitted from Core's optional `axiom.ci-diagnostics.v1` block (non-authority; at most 10 per severity type). `0` when the release or result carries no valid diagnostics block. |
| `diagnostics-omitted-count` | Number of Core diagnostic items not emitted because the per-severity platform cap (10) was reached; `0` when nothing was omitted. |
| `capsule-status` | Evidence-capsule follow-up outcome (non-authority; never changes `verdict` or `exit-code`): `unsupported` before `v0.8.0`, `not-attempted` when prove did not complete in-contract, `produced` when export and verify both PASS, `not-produced` otherwise. |
| `capsule-path` | Path to the diagnostic artifact's `capsule/` directory when `capsule-status=produced`; empty otherwise. |
| `capsule-verdict` | Core's `verdict` from the validated `axiom.cert-capsule-verify.v1` document (`PASS`/`FAIL`) when `produced`; empty otherwise. |
| `capsule-integrity` | Core's `capsuleIntegrity` (`PASS`/`FAIL`) when `produced`; empty otherwise. Structural capsule-directory verification, separate from the claim status. |
| `capsule-claim-status` | Core's `claimStatus` (`PASS`/`FAIL`/`UNKNOWN`) from the validated verify document when `produced`; empty otherwise. |
| `capsule-assessment-completeness` | Core's `assessmentCompleteness` (`COMPLETE`/`INCOMPLETE`) when `produced`; empty otherwise. `COMPLETE` means every claim assessment was produced and the consumer recomputation PASSed; a structural verify verdict is never reported as a completed claim assessment on its own. |
| `capsule-claim-assessments` | Core's `claimAssessments` array (compact JSON) when `produced`; empty otherwise. Per-claim axis assessments verbatim. |
| `capsule-provenance-status` | Core's `provenanceAnchorStatus` (`PASS`/`FAIL`/`UNKNOWN`, `UNKNOWN` on the offline path) when `produced`; empty otherwise. |
| `bundle-status` | Evidence Bundle v2 follow-up outcome (non-authority; never changes `verdict` or `exit-code`): `unsupported` before `v0.9.0` (no `manifest.evidenceVerifierSha256`), `not-attempted` when opt-in is off, prove did not complete in-contract, or accounting is broken, `produced` when the canonical certificate export, bundle export, and `evidence-verify verify --profile core` all PASS, `not-produced` otherwise. |
| `bundle-path` | Path to the diagnostic artifact's `evidence-bundle/` directory when `bundle-status=produced`; empty otherwise. |
| `bundle-verify-exit` | Exit code of Core's `evidence-verify verify --profile core` (0/1/2/3) when the verify step ran and its outcome validated; empty otherwise. Non-authority. |
| `bundle-evidence-digest` | Core's `evidenceDigest` from the validated `axiom.evidence-bundle.verify.v1` outcome when `produced`; empty otherwise. |
| `bundle-provenance-digest` | Core's `provenanceDigest` from the validated verify outcome when `produced`; empty otherwise. Never a semantic identity. |
| `bundle-digest` | Core's `bundleDigest` from the validated verify outcome when `produced`; empty otherwise. |
| `bundle-cert-count` | Core's `certCount` from the validated verify outcome when `produced`; empty otherwise. |
| `bundle-required-legs` | Core's `requiredLegs` (compact JSON array) from the validated verify outcome when `produced`; empty otherwise. |

## Core CI contract mode

A release whose `manifest.json` carries `runtimeContractSha256` ships Core's
external-subject CI contract (P1/P2/P3/P5); official `v0.7.2` is the first such
release. For those releases the Action:

1. verifies the bundled `config/runtime/axiom.runtime-contract.json` against
   `manifest.runtimeContractSha256`;
2. runs `ax version --preflight --json` and fails closed (no verification
   verdict) unless the contract reports `READY` for `linux-x86_64`;
3. runs `ax prove --proposals ... --project <subject> --subject-binding execution-bound --fresh`
   (Core measures the checkout identity; the declared commit in the proposals
   document may be the checkout HEAD or an ancestor of it);
4. runs `ax report --ci-result --state-file <state> --subject-root <subject>`,
   validates the `axiom.ci-result.v1` identity and subject binding, and reports
   Core's `runOutcome.verdict` verbatim.

If any step of that contract fails (preflight not READY, invalid or mismatched
`ci-result` document, exit/verdict contradiction), the Action fails closed with
`verdict=UNKNOWN` or Core's own refusal projection; it never upgrades the
outcome to success.

### Verification authority: scope lock vs propositions (issue #29)

`runOutcome.verdict` from Core's canonical `axiom.ci-result.v1` result remains
the sole machine verdict, but the **authority** behind it is explicit and
fail-closed. The adapter writes a `verdictAuthority` record
(`axiom.github.verdict-authority.v1`) into `diagnostic.json` and the standalone
`verdict-authority.json` of the diagnostic artifact.

- **Rust lane (`runtime-lane: rust-lane`, or auto-selected for a Cargo
  subject) with a workspace `scope-lock-path`:** authority is **`scope-lock`**
  and the propositions document is **advisory**. `ax prove --project` verifies
  the `rust_targets` declared by the scope lock (here
  `subset_crate::checked_add_u8` from `axiom.specs.json`). Claim-form
  propositions (`logic: "axiom-ir-v1"`, `"axiom-claim-ir-v1"`, or
  `"axiom-claim-ir-v2"`) are capability-only intake facts in Core
  (`docs/spec/byo_agent_proposition_contract.md` §14): they install no overlay
  and cannot yield `PROVED`/`DISPROVED`, so a schema-valid claim-form
  proposition honestly reports `INCAPABLE{CLAIM_LANE_NOT_EQUIPPED}`,
  `attempted=false`, `verdict=null`. It is never `MALFORMED_CLAIM_IR`.
- **Other lanes (`smoke`, `real-subject`, pinned consumer):** authority is
  **`propositions`** and the proposals document is authoritative. A `PASS`
  requires every proposition to be `CAPABLE`, attempted, `NOT_DISPROVED`, and
  bound to a display unit target; a non-`PASS` run may honestly carry
  `INCAPABLE` propositions because it claims no pass.
- **Rust lane without a workspace scope lock:** authority is **`undeclared`**
  (the bundle's topic-neutral lock declares no subject target manifest);
  proposals remain advisory and any canonical result is refused fail-closed
  (supply `scope-lock-path`). **Breaking change:** a `runtime-lane: rust-lane`
  run without `scope-lock-path` previously returned `PASS` against the bundle
  lock and now fails closed with `verdict=UNKNOWN` and no canonical result.
  The only remediation is supplying `scope-lock-path`; omitting `runtime-lane`
  does not avoid the Rust lane because a subject checkout containing
  `Cargo.toml` auto-selects `rust-lane`.

Why not force `CAPABLE`/`attempted=true` on the Rust-lane fixture as issue #29
suggested? The Rust-lane verdict is produced by the scope lock + Core's
`rust-lane` projection, not by the claim-form proposition. The fixture already
demonstrates the advisory proposition path (`CLAIM_LANE_NOT_EQUIPPED`,
`attempted=false`) and is asserted as such; asserting `CAPABLE` there would
require a different Core verification lane (`axiom-claim-ir-v2`) that is not
the scope-lock proof. The workflow job `rust-lane` therefore asserts the
scope-lock authority binding, not a proposition-driven verdict.

Fail-closed binding (`scripts/lib/ci_authority.sh`, invoked by
`scripts/run-axiom.sh` after writing `diagnostic.json`):

- Under `scope-lock`: rejects any `MALFORMED_CLAIM_IR` proposition, any
  `CAPABLE`/attempted/verdict-carrying proposition, any installed overlay
  (`overlaySpecRelPaths != []`), a stale subject, a scope-lock or proposals
  digest mismatch, a lock with no `rust_targets`, a display unit or proposition
  target not declared by the lock, a non-verified unit under `PASS`, or `PASS`
  without `basis: PROVEN`.
- Under `propositions`: rejects `PASS` when any proposition is not `CAPABLE`,
  not attempted, not `NOT_DISPROVED`, or not bound to a display unit target;
  also rejects a diagnostic record that disagrees with Core's display rollup.
- On any failure the adapter moves the canonical result to
  `ci-result.rejected.json`, marks both `verdict-authority.json` and
  `diagnostic.json.verdictAuthority` as `valid=false` with the same
  `rejectedReason`, sets `verdict=UNKNOWN`, `canonicalCiResultValid=false`
  plus `result.verdictAuthorityBinding`, writes `adapter-error.txt`, and exits
  non-zero (`ci-result-path` empty, no `PASS` surfaced).

The record is projected verbatim from Core's validated
`display.propositions[]` rollup (never recomputed), so the capability/reason/
attempted/verdict shown in `diagnostic.json` is what Core reported. A record
with `valid: false` (or a `rejectedReason`) can never re-validate.

### Core diagnostics → GitHub annotations (v0.7.3+)

Releases from `v0.7.3` onward may attach the optional additive
`diagnostics` block (`axiom.ci-diagnostics.v1`) to `axiom.ci-result.v1`. The
Action validates the block (schema id, closed `code`/`severity` pairing,
sorted unique units, `totalCount`/`truncated` consistency, ≤100 items, safe
relative `location.file`, 1-based `line <= endLine`, 64-hex `blobSha256`) and
renders each item as a GitHub workflow annotation:

| Core `severity` | Annotation level |
|---|---|
| `error` (`unit.disproved`) | `::error` |
| `warning` (`unit.unresolved`) | `::warning` |
| `info` (`unit.verified`) | `::notice` |

Each annotation carries `file`, `line`, `endLine` and `title` properties when
the item has a Core-resolved `location`; `location: null` items are emitted as
title-only annotations (never given a guessed file or line). Message text and
property values are escaped with the Actions toolkit rules (`%` → `%25`,
CR → `%0D`, LF → `%0A`; properties additionally `:` → `%3A`, `,` → `%2C`).
The Actions runner accepts at most 10 annotations per type per step, so each
severity is capped at 10 and the remainder is reported through
`diagnostics-omitted-count`. Annotations are non-authority: per the runner
implementation they add issues to the log without changing step or job
outcome. The verdict remains `runOutcome.verdict`, and a malformed diagnostics
block is ignored (never promoted, never changing the verdict). Diagnostics
never prove correctness; they only point at where Core itself reported a unit
outcome.

Official `v0.7.2` carries the P1/P2/P3/P5 CI contract (manifest
`runtimeContractSha256` `e9848f2f...733616f`) without `diagnostics`; `v0.7.3`
adds the optional P6 diagnostics block; `v0.8.0` adds the evidence-capsule
follow-up. `v0.7.1` and earlier stay on the legacy path.

### Evidence capsule follow-up (P4 A2, v0.8.0+)

Releases from `v0.8.0` onward expose `ax cert capsule-export --state-file
<state> --out <dir> --json` (`axiom.cert-capsule-export.v1`) and
`ax cert capsule-verify --capsule <dir> --json`
(`axiom.cert-capsule-verify.v1`) as separate commands (`ax prove --capsule-out`
is removed). After an in-contract prove run (exit 0/1 with persisted state) the
Action attempts export, then verify only when export PASSed, and validates both
documents fail-closed:

- Opt-in: the follow-up is OFF by default. Only the `capsule-followup: true`
  input attempts it; with the default `false` the summary records
  `optIn: false` and `capsule-status=not-attempted` (`unsupported` before
  `v0.8.0`) and no capsule command is invoked.
- `capsule-status=produced` only when both validate and PASS; the capsule
  directory, export/verify documents, and `capsule-summary.json` are retained
  in the diagnostic artifact and the `capsule-*` outputs are populated
  verbatim from Core's validated verify document (`capsule-verdict`,
  `capsule-integrity`, `capsule-claim-status`,
  `capsule-assessment-completeness`, `capsule-claim-assessments`,
  `capsule-provenance-status`). Every one of them is empty whenever
  `capsule-status` is not `produced`.
- Any export refusal, malformed document, or verify failure yields
  `capsule-status=not-produced` (with Core's refusal detail recorded verbatim)
  and removes the capsule directory.
- Non-authority: capsule results never change `verdict`, `exit-code`, or the
  step/job outcome. The verify `verdict` verifies the capsule directory and
  consumer recomputation, not the subject; `claimStatus` and
  `provenanceAnchorStatus` stay `UNKNOWN` on the offline path and are never
  promoted.
- Subject replay dependency roots come from the subject itself: an explicit
  `AXIOM_REPLAY_DEP_PATHS` override wins wholesale, otherwise the adapter
  derives the closure from the subject's own lock (`nix/libp2p.lock`, then
  `nimble.lock`, then `Cargo.lock`) and stages every Nim package at its locked
  full 40-hex revision, re-verifying each staged HEAD against the lock before
  prove; a populated Nimble store is the final fallback. For replay-stamping
  specs the adapter also provisions the contract-pinned Nim component (2.2.10)
  during prove preflight. `capsule-export` still re-executes the replay harness
  under the caller's environment and fails closed when the roots or a
  replay-confirmed disproof are absent. The
  official v0.8.0 bundle does not carry `config/policy/merge_admission.json`,
  which `capsule-export` requires for `policyScope`, so on the official
  v0.8.0 bundle export fails closed (`policy file unreadable`) and the honest
  outcome is `not-produced`. Official v0.8.1+ bundles carry the policy bytes;
  on a hosted runner without the replay dependency roots or a
  replay-confirmed disproof the honest outcome is still `not-produced`
  (Core's refusal detail is recorded verbatim).

### Evidence Bundle v2 follow-up (P4 B3, v0.9.0+)

Releases from `v0.9.0` onward ship the standalone `evidence-verify` binary in
the release bundle (root `evidence-verify`, digest-bound by
`manifest.evidenceVerifierSha256`, optional `manifest.verifierBuildId`). The
adapter verifies the extracted binary against the manifest digest before any
prove run, and after an in-contract prove run (exit 0/1 with persisted state)
the opt-in `bundle-followup: true` input runs the canonical admission export
chain as a non-authority follow-up:

1. `ax cert export --vault <state>/build/certificates --out
   <diagnostic>/canonical-export --target <unit> ... --json` where the targets
   are the proof state's sealed `unitEvidenceRefs[].canonicalEvidence` unit
   keys; the document must validate as `axiom.cert-export.v1` and PASS.
2. `ax cert verify-export --bundle <diagnostic>/canonical-export/vault --target
   <unit> ... --json`; the document must validate as
   `axiom.cert-verify-export.v1` and PASS.
3. `evidence-verify export <state> <repository> <commit> <base>
   <subject-dir> <diagnostic>/evidence-bundle --canonical-export
   <diagnostic>/canonical-export --propositions <map> --head-sha <commit>`
   with the run envelope from the GitHub environment (``run-id``,
   ``run-attempt``, ``event``, ``workflow-path``, ``workflow-ref``). The
   proposition map (`propositionHash` -> `canonicalProposition`) is built from
   the proof state's sealed `canonicalEvidence` rows; the certificate bodies do
   not persist the proposition text.
4. `evidence-verify verify <diagnostic>/evidence-bundle --profile core --json`;
   the outcome must validate as `axiom.evidence-bundle.verify.v1` (six named
   legs, closed leg statuses, `requiredLegs` subset, 64-hex digests, and Core's
   fail-closed exit/required-leg coupling). `--profile core` requires only the
   bundle legs (`bundleContent`, `certEvidence`, `subjectBinding`); `kernel`,
   `provenance`, and `mergeAuthority` stay `NOT_CHECKED` and are never promoted
   by the adapter.

- Opt-in: default `false`; when off the summary records `optIn: false` and
  `bundle-status=not-attempted` (or `unsupported` before `v0.9.0`) and no
  bundle command is invoked.
- `bundle-status=produced` only when the canonical export, export
  verification, bundle export, and verify all PASS; the `evidence-bundle/`
  directory, `canonical-export/` set, and per-step documents are retained in
  the diagnostic artifact and the bundle outputs are populated verbatim from
  Core's validated verify outcome. Every one of them is empty whenever
  `bundle-status` is not `produced`.
- Any refusal, malformed document, or non-PASS verify yields
  `bundle-status=not-produced` with Core's refusal detail recorded verbatim
  and removes the `evidence-bundle/` directory.
- Non-authority: bundle results never change `verdict`, `exit-code`, or the
  step/job outcome. The bundle verify outcome verifies a bundle directory
  (self-consistency and certificate identity recomputation), not the subject;
  it is never mapped into `runOutcome.verdict`.
- The Action never provisions Lean/Z3/Nim for `--kernel` re-execution and does
  not call the GitHub checks/ruleset APIs for the provenance/merge-authority
  legs; the follow-up stays on `--profile core`.
- `evidence-verify export` measures the live toolchain (`proofs/lean-toolchain`,
  `lean --version`, and the pinned Z3 binary against
  `data/policy/z3_binary_checksums.json`) and fails closed when the caller
  environment lacks the Core-documented Lean/Z3 toolchain; the honest outcome
  is `bundle-status=not-produced` with Core's refusal detail recorded verbatim.

In `ci-result` mode Core validates the subject checkout fail-closed: the
worktree must be clean, the `origin` remote must match the declared
`subject.repository`, and **every** presence-optional Core overlay whose
governed module exists in the checkout must match the overlay's blob pin. A
tree containing a same-path module with different bytes (for example
`libp2p/protocols/kademlia/protobuf.nim` when citing the ticket-wait overlay's
pinned commit) is refused with exit 3 (`INVALID_INPUT`), not treated as
inert.

## Usage

```yaml
permissions:
  contents: read

jobs:
  axiom:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@<full-commit-sha>
        with:
          persist-credentials: false

      - id: axiom
        uses: Archright/Axiom_for_Github_Actions@<full-commit-sha>
        continue-on-error: true
        with:
          axiom-release-tag: v0.10.4
          proposals-path: .github/axiom/proposals.json
          subject-path: .
          artifact-name: axiom-diagnostic

      - if: steps.axiom.outputs.exit-code == '0'
        run: echo "Axiom verification passed (exit 0)"
```

`proposals.json` (schema v2) must declare `subject.repository` and a 40-hex
SHA-1 `subject.commit` claim. On releases without the CI contract the claimed
commit must equal the checkout HEAD exactly. On releases with the CI contract
(`execution-bound`), Core measures the checkout and accepts a declared commit
equal to, or an ancestor of, the measured HEAD (for example a PR head commit
when the checkout is the merge commit); the subject checkout must have an
`origin` remote whose repository matches the declared `subject.repository`.
The Action never rewrites the proposals document.

Canonical claim-form example (`logic: "axiom-ir-v1"`):

```json
{
  "schema_version": 2,
  "subject": {"repository": "owner/repo", "commit": "<40-hex-sha1>"},
  "agent": {"id": "my-agent", "version": "1.0.0"},
  "propositions": [
    {
      "id": "claim-1",
      "target": "module::symbol",
      "logic": "axiom-ir-v1",
      "expression": "BIN(boEq,V(n:BV64),L(5))"
    }
  ]
}
```

`axiom-ir-v1` accepts only a canonical serialized Axiom `IRExpr` string (see
Axiom Core `docs/spec/byo_agent_proposition_contract.md` section 14). The
grammar is closed: bare `true`/`false` is not an `IRExpr` and `L(true)` is not
a Bool literal -- `L(n)` is an integer (`BV64`) literal. Bool terms are
comparisons or Boolean operators; for example `BIN(boEq,L(0),L(0))` is the
canonical always-true Bool expression. A structured claim uses
`logic: "axiom-claim-ir-v1"` with a JSON-object `expression` such as
`{"version":1,"targets":["module::symbol"],"post":["BIN(boEq,V(n:BV64),L(5))"]}`.
A malformed claim expression is classified `MALFORMED_CLAIM_IR` (an
`INCAPABLE` capability fact, not a document rejection) and is never accepted
as a looser spelling.

## Runtime prerequisites

The Action verifies and runs the official `ax` bundle. For releases whose
manifest carries `runtimeContractSha256`, the adapter reads the verified Core
runtime contract (`config/runtime/axiom.runtime-contract.json`) and provisions
the REQUIRED components from Core's own manifest (`officialSource` and pinned
`sha256` assets; no adapter-side version table):

- `z3`: the pinned archive is downloaded, digest-checked, extracted under
  `$RUNNER_TEMP/axiom-integration/runtime`, exported as `AXIOM_Z3_PATH`, and
  its `bin/` directory prepended to `PATH` for prove solver subpaths.
- `libpcre3`: when absent from the runner, the pinned package is downloaded,
  digest-checked, staged (not extracted onto `/`, avoiding the merged-usr
  symlink hazard), copied into `/usr/lib/x86_64-linux-gnu`, and `ldconfig` is
  refreshed. This is a host library-directory change and requires root or
  passwordless `sudo`; without that privilege the adapter records the honest
  refusal (`runtime-bootstrap.json` `status=blocked`) and proceeds to Core
  preflight, which fails closed with its own blocker.
- `git`: presence check only; not provisioned.
- `CONDITIONAL` components not selected by the requested lanes (for example
  `nim` when no replay-stamping spec is selected, or `charon`/`rustup`/`lean`
  when only the replay lane is selected): recorded as `skipped` and never
  provisioned.

### Replay-stamping lanes (Nim 2.2.10 + subject dependency roots)

When a lane-form proposition's `specId` resolves to a verified-bundle spec
document (`config/spec/**/*.json`) that declares a `replay` harness object,
the adapter selects the Core contract lane that provisions the `nim` component
(the minimal lane from the component's `requiredFor`; contract-driven, no
hardcoded spec id) and passes it to runtime bootstrap and Core preflight in
addition to any explicit/auto `runtime-lane`:

- `nim`: the pinned official archive is downloaded from `officialSource`,
  SHA-256 checked against the contract, extracted under
  `$RUNNER_TEMP/axiom-integration/runtime`, and its `bin/` directory prepended
  to `PATH`; `nim --version` must contain the contract `expectedVersion`
  (2.2.10). Core preflight then checks `nim` as `OK` instead of
  `NOT_SELECTED`.
- Subject replay dependency roots are resolved before prove, in this order:
  1. an explicit `AXIOM_REPLAY_DEP_PATHS` (`:`-separated existing package
     roots) wins wholesale, exactly like Core — the subject lock is not
     consulted;
  2. otherwise the closure is derived from the subject's own lock
     (`scripts/lib/ci_replay_closure.sh`): `nix/libp2p.lock` (Nimble lockfile
     schema version 2), else `nimble.lock` at the subject root, else
     `Cargo.lock` (Rust: git dependencies at their recorded full 40-hex
     revision, registry crates via `cargo vendor --locked`). Every
     Nim package is staged at its locked full 40-hex revision under
     `$RUNNER_TEMP`, its HEAD is verified against the lock, and the staged
     roots are re-asserted immediately before prove. `*.nimble` `requires`
     are used only as a diagnostic fallback when no lock exists (they carry
     no pinned revisions and are never staged, nor is "latest");
  3. otherwise a populated Nimble store under `$HOME/.nimble/{pkgs2,pkgcache,pkgs}`.
  A subject with no lock and no populated store fails closed before `ax prove`
  with a named `AXIOM_REPLAY_DEP_PATHS` / subject dependency roots diagnostic;
  a lock that is malformed (for example a `vcsRevision` that is not a full
  40-hex commit) or a staged HEAD that differs from the lock fails closed and
  never builds a different closure. `replay-prerequisites.json` records where
  the closure came from (`dependencyRoots.source=subject-lock`,
  `derivedFrom.{path,commit,sha256}`, and the staged `packages`). The adapter
  never lets a replay that cannot execute degrade silently to
  `propositionVerdict=UNKNOWN`.

### Rust lane (`runtime-lane: rust-lane`, or automatic for a Cargo subject)

When `rust-lane` is selected, the adapter also provisions the contract's
CONDITIONAL components for that lane, still driven only by the verified
contract's pins and digests:

- `charon`: the pinned supply-pin tarball is downloaded from
  `officialSource`, digest-checked, and `charon` + `charon-driver` are
  extracted into `$RUNNER_TEMP/axiom-integration/runtime/charon-bin`. The
  adapter verifies the first `charon version` line equals the contract's
  `expectedVersion` (full identity pin) before exporting `AXIOM_CHARON_BIN` and
  prepending the directory to `PATH`.
- `rustup`: the pinned `rustup-init` archive is downloaded from
  `officialSource`, digest-checked, and installs an isolated
  `RUSTUP_HOME`/`CARGO_HOME` under the runtime directory with the contract's
  pinned toolchain (minimal profile) plus `rustc-dev`, `llvm-tools`, and
  `rust-src`. Both homes are exported so the pinned `charon-driver` resolves
  the toolchain.
- `lean`: the pinned elan installer is downloaded (tag derived from the
  contract asset annotation), digest-checked, and installs
  `leanprover/lean4:v<expectedVersion>` into an isolated `ELAN_HOME`; `lake
  --version` must report the pinned version. `ELAN_HOME` is exported.

Provisioning is fail-closed on an unknown contract schema, unsupported
platform, missing pinned digest, download failure, digest mismatch, identity
mismatch, or incomplete toolchain. The subject working tree is never touched.
Core's `ax version --preflight --json [--lane <lane>]` remains the final READY
authority; the adapter never decides readiness from its own provisioning. The
summary is written to `runtime-bootstrap.json` in the diagnostic artifact
(`diagnostic.json.runtimeBootstrap`), and `diagnostic.json.runtimeLane` /
`diagnostic.json.scopeLock` record the selected lane and lock source.

Legacy releases (no `runtimeContractSha256`) have no runtime contract; callers
still need `git`, `curl`, `tar`, `sha256sum`, `jq`, `gh`, and `libpcre3` on
the runner. For lanes that require other CONDITIONAL components not selected
by the adapter (for example Lean kernel verification), the Core-documented
toolchain and replay dependencies remain runner prerequisites; the adapter
records them as skipped and never provisions them. On releases carrying the CI
contract, `ax version --preflight --json [--lane <lane>]` enforces the Core
runtime contract (REQUIRED components on `linux-x86_64`: `z3` 4.13.3, `git`,
`libpcre3`; plus `charon`, `rustup`, `lean` for `rust-lane`; plus `nim` for
the contract's replay lane when a replay-stamping spec is selected) before
`ax prove` runs (see `docs/integration-contract.md` §4–§5).

### Verified end-to-end on v0.10.1 (GitHub-hosted `ubuntu-24.04`)

- **Positive Rust-lane run**: https://github.com/Archright/axiom-rust-customer-fixture/actions/runs/52880736678
  (customer fixture `Archright/axiom-rust-customer-fixture`, pinned Action, `axiom-release-tag: v0.10.1`,
  `runtime-lane: rust-lane`, `scope-lock-path: data/verification_scope.lock`, execution-bound).
  - `runtimeBootstrap`: `status=ok`, `lane=rust-lane`, provisioned `z3` 4.13.3, `libpcre3`,
    `lean` 4.33.0, `charon` 0.1.281 (`798016509139eb51f0d764645f76d068d34ba5f6`), `rustup`
    toolchain `nightly-2026-09-17`; `runtime-preflight.json` READY (`lanes=["rust-lane"]`,
    `blockers=[]`).
  - `ax prove` exit `0`, `done: verified=1/1 failed=0 unknown=0 error=0`; VERIFIED certificate
    `8fd2dae5215d11192e40e753a5e917bc4c8504abfedf2328f98fa409f218fc87.json` (path recorded in
    `ax_prove.log`, copied into the diagnostic artifact).
  - canonical `axiom.ci-result.v1`: `runOutcome.verdict=PASS`, `basis=PROVEN`,
    `gateVerdict=PASS`, `exit.axis=CONTINUE`, `exit.exitCode=0`,
    `subjectStatus.matchesCurrent=true`, `bindingMode=execution-bound`, `claimRelation=exact`;
    Action `ci_result_validate` PASS.
  - negative controls in the same run: nonexistent target → exit `3` (`INVALID_INPUT`), no proof
    state, 0 certificates; undeclared target → exit `1`, `unknown`, 0 certificates; unsupported
    syntax (`f64` arithmetic outside the closed subset) → exit `1`, `unknown` reason contains
    `out-of-subset grammar`, 0 certificates.
- **Preflight negative controls on a fresh runner** (no provisioning):
  https://github.com/Archright/axiom-rust-customer-fixture/actions/runs/52880736584
  - official v0.10.1 bundle attestation (`gh attestation verify`) and `SHA256SUMS` verified;
  - missing `charon`/`rustup`/`lean` → `ax version --preflight --lane rust-lane --json` exit `3`,
    `NOT_READY`, those components `BLOCKED`;
  - charon identity mismatch (`0.1.281 (cde1085a...)`) → exit `3`, `NOT_READY`, `charon` `BLOCKED`
    with the observed mismatch line;
  - pinned charon version without sibling `charon-driver` → exit `3`, `NOT_READY`, `charon`
    `BLOCKED`.
- **Official release**: https://github.com/Archright/Axiom/releases/tag/v0.10.1 — immutable,
  author `axiom-release-authority[bot]`, tag commit
  `f47218c3e7749cd83b67dbb4ec5bc9e23964b33e`, `runtimeContractSha256=e64a08a3...`,
  `evidenceVerifierSha256=9624101b...`, attestation verified against `release-ship.yml` on
  `refs/heads/main`.
- **Action CI on v0.10.1**: post-merge CI run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/52882395665 (Static
  validation, Smoke run, Real public SHA-1 subject verification, Rust lane pinned Axiom release)
  and Pinned Consumer run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/52882395628 — green.

### Verified end-to-end on v0.10.3 (GitHub-hosted `ubuntu-24.04`)

- **Official release**: https://github.com/Archright/Axiom/releases/tag/v0.10.3 — immutable,
  author `axiom-release-authority[bot]`, published 2027-01-01T03:20:39Z, tag peel
  `03f0c117f2eb8aa26f6bd0b465f7a7bfde3eb2e0`, release-ship run
  https://github.com/Archright/Axiom/actions/runs/53080407663 success. Assets:
  `axiom-bundle-v0.10.3-linux-x86_64.tar.gz` sha256 `922f1459...`, `manifest.json` sha256
  `96a3eb97...`, attestation subject sha256 `922f1459...`; manifest fields:
  `binarySha256=189cc9f2...`, `evidenceVerifierSha256=78788d32...`,
  `runtimeContractSha256=86b8c3a4...`, `proofsPayloadSha256=2cae0730...`.
- **Pin PR**: https://github.com/Archright/Axiom_for_Github_Actions/pull/38 (head `82b3966`,
  merged as `8cd3e68a5b7b67f278271de259cfacdd680c9648aea59bebf7fe6bd84d137b00`): CI run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/53083564418 — Static
  validation, Smoke run pinned Axiom release, Real public SHA-1 subject verification, Rust lane
  pinned Axiom release all success. Artifacts from that run:
  - `axiom-diagnostic-rust-lane`: `axiomRelease={tag: v0.10.3, manifestSha256: 96a3eb97...,
    tarballSha256: 922f1459...}`; `runOutcome={verdict: PASS, basis: PROVEN, gateVerdict: PASS}`;
    `verdictAuthority={valid: true, kind: scope-lock, proposalsRole: advisory, scopeLock: {source:
    workspace, sha256: 91d50efc...}, entries: [{id: rust-lane-1, capabilityStatus: INCAPABLE,
    capabilityReason: CLAIM_LANE_NOT_EQUIPPED, attempted: false, verdict: null}]}`; bundle
    verifier sha256 `78788d32...`; `ax v0.10.3`; unit `subset_crate::checked_add_u8` verified.
  - `axiom-diagnostic-real-subject`: `axiomRelease.tag=v0.10.3`; `runOutcome={verdict: FAIL,
    basis: DISPROVED, gateVerdict: FAIL, differential: "defect-sat/control-unsat"}`;
    `verdictAuthority={valid: true, kind: propositions, proposalsRole: authority, entries:
    [{id: tw-1, capabilityStatus: CAPABLE, attempted: true, verdict: DISPROVED}]}`; replay
    `dependencyRoots.source=subject-lock`; capsule produced.
  - `axiom-diagnostic-smoke`: `runOutcome={verdict: INCONCLUSIVE, basis: NONE}`;
    `verdictAuthority={valid: true, kind: propositions, proposalsRole: authority, entries:
    [{id: smoke-1, capabilityStatus: INCAPABLE, capabilityReason: CLAIM_LANE_NOT_EQUIPPED,
    attempted: false, verdict: null}]}`; bundle verifier sha256 `78788d32...`.
- **Post-merge `main` `8cd3e68`**: CI run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/53083796264 (all four jobs)
  and Pinned Consumer run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/53083796359 — green. The
  Pinned Consumer pins this Action at `df632726ac1a37ab7a402ab7bea905c899000f0a06857b6644c3eda88ae8813c`
  (PR #33/#34 adapter) and runs it against `axiom-release-tag: v0.10.3`; its artifact
  `axiom-diagnostic-pinned` records `axiomRelease={tag: v0.10.3, manifestSha256: 96a3eb97...,
  tarballSha256: 922f1459...}`, `runOutcome={verdict: INCONCLUSIVE, basis: NONE}`,
  `verdictAuthority={valid: true, kind: propositions, proposalsRole: authority, entries:
  [{id: pinned-1, capabilityStatus: INCAPABLE, capabilityReason: CLAIM_LANE_NOT_EQUIPPED,
  attempted: false, verdict: null}]}`, bundle verifier sha256 `78788d32...`, capsule and bundle
  `not-produced`.
- **Basis vocabulary**: Core v0.10.3 adds `SPEC_INJECTION` to the closed `RunVerdictBasis` enum
  (FAIL-only: a differential control carrier was SAT). `scripts/lib/ci_contract.sh` accepts
  `FAIL` with `DISPROVED`/`SPEC_INJECTION`/`NONE`; the drift guard in
  `tests/test_ci_contract.sh` compares against the vendored v0.10.4 vocabulary
  manifests (`tests/fixtures/core_run_verdict_basis_v0.10.4.json`,
  `tests/fixtures/core_evidence_class_v0.10.4.json`); the v0.10.3 enum manifest was
  re-vendored at v0.10.4 where `SPEC_INJECTION` remains.

### Verified end-to-end on v0.10.4 (GitHub-hosted `ubuntu-24.04`)

- **Official release**: https://github.com/Archright/Axiom/releases/tag/v0.10.4 — immutable,
  author `axiom-release-authority[bot]`, published 2027-01-02T18:06:47Z, tag peel/source commit
  `a33803d1f74589780fa6f67f2090a9711572bdd9`, release-ship run
  https://github.com/Archright/Axiom/actions/runs/53335269181 success (validation-only run
  https://github.com/Archright/Axiom/actions/runs/53334381745 success). Assets:
  `axiom-bundle-v0.10.4-linux-x86_64.tar.gz` sha256 `8b31ea6f...`, `manifest.json` sha256
  `39a208b3...`; the bundle attestation was verified by the Action against
  `.github/workflows/release-ship.yml` on `refs/heads/main` (subject sha256 `8b31ea6f...`,
  `sourceRepositoryDigest=a33803d1...`, invocation run `53335269181`). Manifest fields:
  `binarySha256=19772f7d...`, `evidenceVerifierSha256=cb289d22...`,
  `runtimeContractSha256=0823451b...`, `proofsPayloadSha256=b3832941...`,
  `verifierBuildId=20faea90...`.
- **Pin PR**: https://github.com/Archright/Axiom_for_Github_Actions/pull/40 (head `a2f1b74`,
  merged as `d179a022608ade99c4fb729f16e341ba343857a1b3b3e7f6804309ef1accdb47`): CI run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/53337952117 — Static
  validation, Smoke run pinned Axiom release, Real public SHA-1 subject verification, Rust lane
  pinned Axiom release all success. Artifacts from that run:
  - `axiom-diagnostic-rust-lane`: `axiomRelease={tag: v0.10.4, manifestSha256: 39a208b3...,
    tarballSha256: 8b31ea6f...}`; `runtimeLane=rust-lane`;
    `runOutcome={verdict: PASS, basis: PROVEN, gateVerdict: PASS,
    evidenceClass: fresh-verification}`; `verdictAuthority={valid: true, kind: scope-lock,
    proposalsRole: advisory, scopeLock: {source: workspace, sha256: 30107d79...}, entries:
    [{id: rust-lane-1, capabilityStatus: INCAPABLE, capabilityReason: CLAIM_LANE_NOT_EQUIPPED,
    attempted: false, verdict: null}]}`; bundle verifier sha256 `cb289d22...`; `ax v0.10.4`;
    unit `subset_crate::checked_add_u8` verified (`done: verified=1/1 failed=0 unknown=0 error=0`).
  - `axiom-diagnostic-real-subject`: `axiomRelease.tag=v0.10.4`;
    `runOutcome={verdict: FAIL, basis: DISPROVED, gateVerdict: FAIL,
    differential: "defect-sat/control-unsat", evidenceClass: replay-confirmed}`;
    `verdictAuthority={valid: true, kind: propositions, proposalsRole: authority, entries:
    [{id: tw-1, capabilityStatus: CAPABLE, attempted: true, verdict: DISPROVED}]}`; replay
    `dependencyRoots.source=subject-lock` (21 packages from `nix/libp2p.lock` at
    `583f2c2e0bb005a82af40eed73d1dbb6ea798227`); capsule `produced` (export/verify `PASS`,
    `capsuleIntegrity=PASS`, `claimStatus=UNKNOWN`, `assessmentCompleteness=COMPLETE`,
    `provenanceAnchorStatus=UNKNOWN`); bundle `not-produced` (`no sealed canonicalEvidence rows
    in the proof state`).
  - `axiom-diagnostic-smoke`: `runOutcome={verdict: INCONCLUSIVE, basis: NONE,
    evidenceClass: none}`; `verdictAuthority={valid: true, kind: propositions,
    proposalsRole: authority, entries: [{id: smoke-1, capabilityStatus: INCAPABLE,
    capabilityReason: CLAIM_LANE_NOT_EQUIPPED, attempted: false, verdict: null}]}`; bundle
    verifier sha256 `cb289d22...`; capsule and bundle `not-produced`.
- **Post-merge `main` `d179a02`**: CI run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/53338356772 (all four jobs)
  and Pinned Consumer run
  https://github.com/Archright/Axiom_for_Github_Actions/actions/runs/53338356749 — green. The
  Pinned Consumer pins this Action at `2b0758ac65b02ebd3986137f5cae2734391f552aea598e14b9038c7534521cfc`
  (PR #38/#39 adapter) and runs it against `axiom-release-tag: v0.10.4`; its artifact
  `axiom-diagnostic-pinned` records `axiomRelease={tag: v0.10.4, manifestSha256: 39a208b3...,
  tarballSha256: 8b31ea6f...}`, `runOutcome={verdict: INCONCLUSIVE, basis: NONE,
  evidenceClass: none}`, `verdictAuthority={valid: true, kind: propositions, proposalsRole:
  authority, entries: [{id: pinned-1, capabilityStatus: INCAPABLE, capabilityReason:
  CLAIM_LANE_NOT_EQUIPPED, attempted: false, verdict: null}]}`, bundle verifier sha256
  `cb289d22...`, capsule and bundle `not-produced`.
- **Evidence-class contract**: Core v0.10.4 (#1778, closing #1779) makes `runOutcome.evidenceClass`
  a required closed-vocabulary field coupled to verdict/basis: `FAIL`/`DISPROVED` names
  `replay-confirmed`/`solver-model`/`mixed`, `PASS`/`PROVEN` names
  `fresh-verification`/`solver-proof`/`mixed`, and every other pair carries `none`.
  `scripts/lib/ci_contract.sh` keeps accepting pre-v0.10.4 documents that omit the field, but
  fails closed from v0.10.4 on a missing, unknown, or incoherent value with named reasons
  (`RUN_OUTCOME_EVIDENCE_CLASS_MISSING`/`_UNKNOWN`/`_MISMATCH`); the drift guards in
  `tests/test_ci_contract.sh` compare both vocabularies and their coupling against
  `tests/fixtures/core_run_verdict_basis_v0.10.4.json` and
  `tests/fixtures/core_evidence_class_v0.10.4.json`.
- **Fix inclusion**: the v0.10.4 code fixes are #1775 (certificate identity /
  `CERT_NO_BODY_FOR_TARGET`), #1778 (closing #1779; claim accounting and `evidenceClass`), and
  #1785-#1792 (source-grounded claim-v2 prove/replay slices for #1783). #1781 (`SPEC_INJECTION`)
  was already in v0.10.3 and is not claimed as new in v0.10.4.

## What this Action does not do

- It does **not** implement a GitHub App, a SaaS service, a dashboard, or a server. It
  does emit GitHub workflow annotation commands (log issues, non-authority) from
  Core's optional `axiom.ci-diagnostics.v1` block; it does not call the Checks API
  and does not derive diagnostics or source locations itself.
- It does **not** treat annotations or diagnostics as proof of correctness:
  `runOutcome.verdict` is the sole machine verdict.
- It does **not** re-implement or override Axiom's verdicts. `runOutcome.verdict` is
  authoritative; `gateVerdict` is a serialization projection.
- It does **not** bind a PR head/merge SHA dynamically into a proposals document.
  Axiom propositions schema v2 requires a full 40-hex SHA-1
`subject.commit`; a subject checkout using SHA-256 git object format (64-hex
HEAD) is rejected fail-closed with an explicit adapter error.
- It does **not** rewrite a proposals document's subject commit; under Core's
  `execution-bound` contract Core measures the checkout and records the
  declared claim separately, accepting an exact or ancestor declared commit.
- It does **not** claim Evidence Bundle v2 support on releases before
  `v0.9.0`; official `v0.9.0` ships the standalone `evidence-verify` binary (and v0.9.1
  adds the export policy digest inputs to the bundle) and
  the adapter consumes the canonical-export bundle chain as an opt-in
  non-authority follow-up. Neither a capsule result nor a bundle result is a
  subject verdict.
- It derives subject replay dependency roots from the subject's own lock
  (`nix/libp2p.lock` / `nimble.lock` / `Cargo.lock`) instead of a bundled
  dependency list, and stages each Nim package at its locked full 40-hex
  revision. An explicit `AXIOM_REPLAY_DEP_PATHS` override wins wholesale and
  a populated Nimble store is the fallback; a subject with no lock and no
  populated store fails closed before prove, a malformed lock or a
  staged-HEAD mismatch fails closed. Runtime bootstrap covers the
  `REQUIRED` components declared in the verified
  Core runtime contract (z3, libpcre3, git presence), that lane's `charon`,
  `rustup`, and `lean` components when `rust-lane` is selected, and the
  contract-pinned `nim` component when a replay-stamping spec selects the
  replay lane. Lean kernel/replay lanes other than `rust-lane` are not
  provisioned.
- It does **not** run `evidence-verify --kernel` or the full profile, and does
  not supply external GitHub observations for the `provenance` or
  `mergeAuthority` legs; the follow-up uses `--profile core` and never promotes
  a `NOT_CHECKED` leg.

## Layout

```
README.md
.gitattributes
action.yml
scripts/run-axiom.sh
scripts/validate.sh
scripts/lib/exit_projection.sh
scripts/lib/ci_authority.sh
scripts/lib/ci_contract.sh
scripts/lib/ci_diagnostics.sh
scripts/lib/ci_capsule.sh
scripts/lib/ci_bundle.sh
scripts/lib/ci_runtime.sh
scripts/lib/ci_replay.sh
scripts/lib/ci_replay_closure.sh
tests/test_exit_projection.sh
tests/test_ci_authority.sh
tests/test_ci_diagnostics.sh
tests/test_ci_contract.sh
tests/test_ci_capsule.sh
tests/test_ci_bundle.sh
tests/test_ci_runtime.sh
tests/test_ci_replay.sh
tests/test_ci_replay_closure.sh
tests/fixtures/
.github/workflows/ci.yml
.github/workflows/pinned-consumer.yml
docs/architecture.md
docs/integration-contract.md
docs/adr/0001-composite-action.md
```

## License

Apache-2.0. See `LICENSE`.
