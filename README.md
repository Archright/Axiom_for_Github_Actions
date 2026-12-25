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

This is an **architecture and minimal skeleton** stage. The repository contains:

- `action.yml` — a Composite Action entry point.
- `scripts/run-axiom.sh` — the verification/execution wrapper, with a pure
  `scripts/lib/exit_projection.sh` library and `scripts/validate.sh` local checks.
- `.github/workflows/ci.yml` — static validation, a live smoke run against the
  pinned official release, and a real public SHA-1 subject verification.
- `.github/workflows/pinned-consumer.yml` — live verification that an external
  caller can pin this Action by its full commit SHA.
- `docs/` — architecture, integration contract, and the Composite Action ADR.

The Action exposes **only** interfaces that are real and verified against the official
Axiom v0.7.1 release. Callers should pin the Action by its full commit SHA, for example
`uses: Archright/Axiom_for_Github_Actions@<full-commit-sha>` (this SHA-256 repository uses
64-hex commit IDs, which the Actions runner accepts as full-length commit SHAs).

| Input | Purpose |
|---|---|
| `axiom-release-tag` | Official Axiom release tag (`vX.Y.Z`). |
| `proposals-path` | Workspace-relative path to an Axiom proposals JSON document (schema v2). |
| `subject-path` | Optional workspace-relative path to the subject checkout (default: workspace root). Must be a SHA-1 checkout (40-hex HEAD). |
| `subject-repository` | Optional authoritative subject repository slug passed as `AXIOM_SUBJECT_REPOSITORY` (default: `github.repository`). Set when the subject is a different repository than the caller. |
| `artifact-name` | Name of the uploaded Axiom CI Diagnostic Artifact. |

| Output | Meaning |
|---|---|
| `exit-code` | Exact `ax prove` process exit code (`0`/`1`/`2`/`3`/`4`). |
| `verdict` | Mechanical projection of `exit-code` (`PASS` / `VERIFICATION_FAILURE` / `INTERNAL_ERROR` / `INVALID_INPUT` / `NOT_CURRENT` / `UNKNOWN`). Exit `1` collapses Core's `FAIL`/`BLOCKED`/`INCONCLUSIVE`; it is not an independent Core verdict. |
| `report-path` | Path to the persisted proof-state copy in the diagnostic directory, if produced. |

The wrapper maps the exit code mechanically (`0`→`PASS`, `1`→`VERIFICATION_FAILURE`,
`2`→`INTERNAL_ERROR`, `3`→`INVALID_INPUT`, `4`→`NOT_CURRENT`, anything else→`UNKNOWN`)
and never upgrades `UNKNOWN`/unsupported to success.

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

      # Core's documented runtime includes libpcre3; the hosted image does not
      # ship it by default and the Action does not provision a runtime.
      - run: |
          sudo apt-get update -qq
          sudo apt-get install -y -qq libpcre3

      - id: axiom
        uses: Archright/Axiom_for_Github_Actions@<full-commit-sha>
        continue-on-error: true
        with:
          axiom-release-tag: v0.7.1
          proposals-path: .github/axiom/proposals.json
          subject-path: .
          artifact-name: axiom-diagnostic

      - if: steps.axiom.outputs.exit-code == '0'
        run: echo "Axiom verification passed (exit 0)"
```

`proposals.json` (schema v2) must declare `subject.repository` and the exact
40-hex SHA-1 `subject.commit` of the subject checkout. For `pull_request`,
`git rev-parse HEAD` is the PR merge commit, not the PR head SHA.

## Runtime prerequisites

The Action verifies and runs the official `ax` bundle; it does not provision a
runtime. Callers need `git`, `curl`, `tar`, `sha256sum`, `jq`, `gh`, and
`libpcre3`. For lanes that execute proofs, the Core-documented toolchain
(Nim 2.2.10, Z3 4.13.3, Lean 4.33.0) and replay dependencies are also required
(see `docs/integration-contract.md` §4–§5).

## What this Action does not do

- It does **not** implement Checks API annotations, a GitHub App, a SaaS service, a
  dashboard, or a server.
- It does **not** re-implement or override Axiom's verdicts. `runOutcome.verdict` is
  authoritative; `gateVerdict` is a serialization projection.
- It does **not** bind a PR head/merge SHA dynamically into a proposals document.
  Axiom propositions schema v2 requires a full 40-hex SHA-1
`subject.commit`; a subject checkout using SHA-256 git object format (64-hex
HEAD) is rejected fail-closed with an explicit adapter error.
- It does **not** claim Evidence Bundle / portable certificate support; that surface is
  not part of the official v0.7.1 distribution.

## Layout

```
README.md
action.yml
scripts/run-axiom.sh
scripts/validate.sh
scripts/lib/exit_projection.sh
tests/test_exit_projection.sh
.github/workflows/ci.yml
.github/workflows/pinned-consumer.yml
docs/architecture.md
docs/integration-contract.md
docs/adr/0001-composite-action.md
```

## License

Apache-2.0. See `LICENSE`.
